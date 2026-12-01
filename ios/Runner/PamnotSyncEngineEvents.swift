import CloudKit
import Foundation
import os

// MARK: - CKSyncEngineDelegate

extension PamnotSyncEngine {
  func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
    // Events of an engine that was released (reset, sync off) are dropped.
    guard isCurrent(syncEngine) else { return }
    let shared = syncEngine === sharedEngine
    switch event {
    case .stateUpdate(let update):
      if (try? store.saveState(update.stateSerialization, shared: shared)) == nil {
        log.error("sync state write failed")
      }
    case .accountChange(let change):
      // A fetch the change cut short ends no `didFetchChanges`.
      fetchingEngines.remove(ObjectIdentifier(syncEngine))
      // Both engines see the same change; the private one reports it.
      if !shared { handleAccountChange(change) }
    case .fetchedDatabaseChanges(let changes):
      handleRemovedZones(changes.deletions.map(\.zoneID), syncEngine: syncEngine, shared: shared)
    case .fetchedRecordZoneChanges(let changes):
      handleFetched(changes, syncEngine: syncEngine)
    case .sentDatabaseChanges(let sent):
      // No zone is ever saved to or deleted from the shared database by its engine.
      guard !shared else { return }
      var known = store.knownZones()
      known.formUnion(sent.savedZones.map(\.zoneID.zoneName))
      known.subtract(sent.deletedZoneIDs.map(\.zoneName))
      try? store.saveKnownZones(known)
      if let failure = sent.failedZoneSaves.first { note(failure.error) }
    case .sentRecordZoneChanges(let sent):
      handleSent(sent, syncEngine: syncEngine)
    case .didFetchRecordZoneChanges(let fetched):
      // An error that ends the whole fetch may end no `didFetchChanges`: it is not running any more.
      // One zone's error does not end it.
      if let error = fetched.error, let code = (error as Error as? CKError)?.code, endsFetch(code) {
        fetchingEngines.remove(ObjectIdentifier(syncEngine))
      }
    case .willFetchChanges:
      fetchingEngines.insert(ObjectIdentifier(syncEngine))
    case .didFetchChanges:
      // Every batch of this fetch is in the inbox (or waits in `undelivered`) by now.
      fetchingEngines.remove(ObjectIdentifier(syncEngine))
      fetchedEngines.insert(ObjectIdentifier(syncEngine))
      lastSync = SyncRecordCodec.milliseconds(Date())
      emit("status")
    case .didSendChanges:
      lastSync = SyncRecordCodec.milliseconds(Date())
      emit("status")
    default:
      break
    }
  }

  func nextRecordZoneChangeBatch(
    _ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine
  ) async -> CKSyncEngine.RecordZoneChangeBatch? {
    guard isCurrent(syncEngine), !sendingPaused else { return nil }
    let scope = context.options.scope
    let changes = syncEngine.state.pendingRecordZoneChanges.filter { scope.contains($0) }
    guard !changes.isEmpty else { return nil }
    return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { recordID in
      await self.recordToSend(recordID, syncEngine: syncEngine)
    }
  }

  /// Builds the record from the outbox and its stored system fields; a change with nothing in the
  /// outbox is dropped.
  private func recordToSend(_ recordID: CKRecord.ID, syncEngine: CKSyncEngine) -> CKRecord? {
    guard let entry = store.outboxEntry(for: recordID) else {
      syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
      return nil
    }
    var payloadAsset: URL?
    if SyncRecordCodec.needsPayloadAsset(entry.wire) {
      payloadAsset = try? store.writePayloadAsset(entry.wire.payload, for: recordID)
      guard payloadAsset != nil else { return nil }  // Tried again on the next send.
    }
    return SyncRecordCodec.record(
      for: entry.wire, base: store.systemFields(for: recordID), payloadAsset: payloadAsset, ink: entry.ink)
  }

  private func isCurrent(_ syncEngine: CKSyncEngine) -> Bool {
    syncEngine === engine || syncEngine === sharedEngine
  }

  /// Zones gone from iCloud go to Dart as `removedZones`: for the shared database, lists whose
  /// owner stopped sharing them or that this user left (`shared:<owner>:list-<id>`).
  private func handleRemovedZones(_ zoneIDs: [CKRecordZone.ID], syncEngine: CKSyncEngine, shared: Bool) {
    let kind: SyncZone.Kind = shared ? .shared : .privateZone
    let removed = zoneIDs.map(SyncZone.name(of:)).filter { SyncZone.kind(of: $0) == kind }
    guard !removed.isEmpty else { return }
    deliver(["removedZones": removed]) {
      if shared {
        // Nothing can be sent there any more.
        self.dropPending(inZones: Set(removed), engine: syncEngine)
        self.store.removeOutbox(inZones: Set(removed))
      } else {
        // Deleted from another device: held, never created again here until Dart turns sync
        // back on; nothing waiting for them is sent.
        let zones = Set(removed)
        try? self.store.saveKnownZones(self.store.knownZones().subtracting(zones))
        if (try? self.store.saveHeldZones(self.store.heldZones().union(zones))) == nil {
          self.log.error("sync held zones not saved")
        }
        self.dropPending(inZones: zones, engine: syncEngine)
        self.store.removeOutbox(inZones: zones)
      }
    }
  }

  private func handleAccountChange(_ change: CKSyncEngine.Event.AccountChange) {
    let kind: String
    switch change.changeType {
    case .signIn: kind = "signedIn"
    case .signOut:
      kind = "signedOut"
      account = "noAccount"
      me = ""
    case .switchAccounts: kind = "switched"
    @unknown default: kind = "switched"
    }
    sendingPaused = true
    log.info("sync account changed: \(kind, privacy: .public)")
    deliver(["account": kind])
  }

  /// What iCloud sends goes to Dart through `deliverFetched`.
  private func handleFetched(_ changes: CKSyncEngine.Event.FetchedRecordZoneChanges, syncEngine: CKSyncEngine) {
    let fetched: [CKRecord] = changes.modifications.map { $0.record }
    let deleted: [CKRecord.ID] = changes.deletions.map { $0.recordID }
    deliverFetched(fetched, deleted: deleted, syncEngine: syncEngine)
  }

  /// Hands [fetched] records of [syncEngine]'s database to Dart as one incoming batch; system
  /// fields are stored and the outbox changed only once the batch is in the inbox. [deleted] are
  /// records iCloud erased. Also used by `refetch`.
  func deliverFetched(_ fetched: [CKRecord], deleted: [CKRecord.ID], syncEngine: CKSyncEngine) {
    var records: [[String: Any]] = []
    var conflicts: [[String: Any]] = []
    var sentKeys: [String] = []
    var adopted: [CKRecord] = []
    var superseded: [CKRecord.ID] = []
    // Only Pamnot records; a zone's share record (`cloudkit.share`) is not one.
    for record in fetched where SyncRef(recordID: record.recordID) != nil {
      switch store.outboxHolds(record) {
      case .none:
        // Nothing waits here: iCloud's version is the current one.
        if let wire = store.incomingWire(record) { records.append(wire) }
        adopted.append(record)
      case .some(true):
        // This device's own version came back: iCloud has it.
        if let ref = SyncRef(recordID: record.recordID) { sentKeys.append(ref.key) }
        adopted.append(record)
        superseded.append(record.recordID)
      case .some(false):
        // Another device changed a record whose local version waits to be sent. The local version
        // must not go out with the new change tag (it would overwrite the other device's): iCloud's
        // version goes to Dart as a conflict, Dart merges and pushes again. If it cannot be read,
        // nothing is stored and the send gets `serverRecordChanged`.
        guard let wire = store.incomingWire(record) else { continue }
        conflicts.append(wire)
        adopted.append(record)
        superseded.append(record.recordID)
      }
    }
    // Deletions in iCloud only erase what Dart already dropped (old tombstones, moved records);
    // a record deleted by the user arrives above as a record marked deleted.
    log.info("sync fetched \(records.count, privacy: .public) records, \(conflicts.count, privacy: .public) conflicts")
    var batch: [String: Any] = [:]
    if !records.isEmpty { batch["records"] = records }
    if !conflicts.isEmpty { batch["conflicts"] = conflicts }
    if !sentKeys.isEmpty { batch["sent"] = sentKeys }
    deliver(batch, then: { [adopted, superseded] in
      for record in adopted { try? self.store.saveSystemFields(of: record) }
      superseded.forEach(self.store.removeOutbox(for:))
      syncEngine.state.remove(pendingRecordZoneChanges: superseded.map { .saveRecord($0) })
      deleted.forEach(self.store.removeSystemFields(for:))
    })
  }

  private func handleSent(_ sent: CKSyncEngine.Event.SentRecordZoneChanges, syncEngine: CKSyncEngine) {
    var sentKeys: [String] = []
    var failed: [[String: Any]] = []
    var conflicts: [[String: Any]] = []
    var retry: [CKSyncEngine.PendingRecordZoneChange] = []
    var missingZones: Set<String> = []
    var missingRecords: [CKRecord.ID] = []
    var lost: [(server: CKRecord, sent: CKRecord)] = []

    for record in sent.savedRecords {
      try? store.saveSystemFields(of: record)
      store.removeOutbox(sentAs: record)
      if store.outboxHolds(record) != nil {
        // Dart pushed a newer version while this one was being sent: that one still goes.
        retry.append(.saveRecord(record.recordID))
      } else if let ref = SyncRef(recordID: record.recordID) {
        sentKeys.append(ref.key)
      }
    }
    for failure in sent.failedRecordSaves {
      let recordID = failure.record.recordID
      switch failure.error.code {
      case .serverRecordChanged:
        // The server's version goes to Dart, which merges and pushes again. If it cannot be
        // read, this device's version is sent again on top of it: nothing is lost.
        // Its system fields are stored and the outbox entry dropped only once Dart has it.
        if let server = failure.error.serverRecord, let wire = store.incomingWire(server) {
          lost.append((server, failure.record))
          conflicts.append(wire)
        } else {
          if let server = failure.error.serverRecord { try? store.saveSystemFields(of: server) }
          retry.append(.saveRecord(recordID))
        }
      // A missing private zone is sorted out below; a missing shared zone (the owner stopped
      // sharing) never is created: that record fails below, and the zone's removal reaches Dart on
      // the next fetch.
      case .zoneNotFound where SyncZone.kind(of: SyncZone.name(of: recordID.zoneID)) == .privateZone:
        missingZones.insert(recordID.zoneID.zoneName)
        missingRecords.append(recordID)
      case .unknownItem:
        store.removeSystemFields(for: recordID)
        retry.append(.saveRecord(recordID))
      default:
        // Dart keeps the record changed and pushes it again later.
        note(failure.error)
        // The same failure ends a fetch of this engine that may end no `didFetchChanges`; a failure
        // of one record or zone does not.
        if endsFetch(failure.error.code) { fetchingEngines.remove(ObjectIdentifier(syncEngine)) }
        let code = failure.error.code == .quotaExceeded ? "quota" : "failed"
        failed.append(["key": SyncRef(recordID: recordID)?.key ?? "", "code": code])
      }
    }
    // Deletes are erases Dart asked for (old tombstones); Dart no longer tracks them, so a failure
    // is tried again here unless the record or its zone is gone already.
    for (recordID, error) in sent.failedRecordDeletes {
      switch error.code {
      case .unknownItem, .zoneNotFound, .userDeletedZone:
        store.removeSystemFields(for: recordID)
      case .permissionFailure:
        // A shared zone this user may no longer change; its removal reaches Dart on a fetch.
        note(error)
        store.removeSystemFields(for: recordID)
      default:
        note(error)
        retry.append(.deleteRecord(recordID))
      }
    }
    sent.deletedRecordIDs.forEach(store.removeSystemFields(for:))

    if !missingZones.isEmpty {
      // A zone known to exist that is missing was deleted in iCloud (another device): it is held,
      // not created again, and its records wait in Dart (still changed) until sync is turned back
      // on. A zone never known here is created as for a first push.
      let known = store.knownZones()
      let deleted = missingZones.intersection(known)
      let neverKnown = missingZones.subtracting(deleted)
      try? store.saveKnownZones(known.subtracting(missingZones))
      if !deleted.isEmpty, (try? store.saveHeldZones(store.heldZones().union(deleted))) == nil {
        log.error("sync held zones not saved")
      }
      queueZones(neverKnown, engine: syncEngine)
      for recordID in missingRecords {
        if deleted.contains(recordID.zoneID.zoneName) {
          store.removeOutbox(for: recordID)
        } else {
          retry.append(.saveRecord(recordID))
        }
      }
    }
    if !retry.isEmpty { syncEngine.state.add(pendingRecordZoneChanges: retry) }
    if failed.isEmpty && !sentKeys.isEmpty { lastError = nil }
    log.info("sync sent \(sentKeys.count, privacy: .public), failed \(failed.count, privacy: .public)")
    var batch: [String: Any] = [:]
    if !sentKeys.isEmpty { batch["sent"] = sentKeys }
    if !failed.isEmpty { batch["failed"] = failed }
    if !conflicts.isEmpty { batch["conflicts"] = conflicts }
    deliver(batch, then: { [lost] in
      var again: [CKSyncEngine.PendingRecordZoneChange] = []
      for (server, sentRecord) in lost {
        try? self.store.saveSystemFields(of: server)
        self.store.removeOutbox(sentAs: sentRecord)
        // A version Dart pushed after the one that lost still goes, on the server's change tag.
        if self.store.outboxHolds(sentRecord) != nil { again.append(.saveRecord(server.recordID)) }
      }
      if !again.isEmpty { syncEngine.state.add(pendingRecordZoneChanges: again) }
    })
  }
}

// MARK: - Zones

extension PamnotSyncEngine {
  /// Adds a `saveZone` for each of [zones] not known to exist and not already waiting.
  func queueZones(_ zones: Set<String>, engine: CKSyncEngine) {
    let waiting = Set(engine.state.pendingDatabaseChanges.compactMap { change -> String? in
      if case .saveZone(let zone) = change { return zone.zoneID.zoneName }
      return nil
    })
    let missing = zones.subtracting(store.knownZones()).subtracting(waiting)
    guard !missing.isEmpty else { return }
    engine.state.add(pendingDatabaseChanges: missing.map { .saveZone(CKRecordZone(zoneID: SyncZone.id($0))) })
  }

  /// Lets the engine create the held zones again (Dart turned sync on).
  func releaseHeldZones() {
    if (try? store.saveHeldZones([])) == nil { log.error("sync held zones not cleared") }
  }

  /// Whether an error of [code] stops the engine's whole fetch (no account, no sign-in, no network,
  /// no room), not only one zone or record. A transient error is retried by the engine itself, and
  /// one zone's error (`zoneNotFound`, `userDeletedZone`, `serverRecordChanged`) leaves the rest of
  /// the fetch running: the engine stays in `fetchingEngines` until `didFetchChanges`.
  func endsFetch(_ code: CKError.Code) -> Bool {
    switch code {
    case .notAuthenticated, .accountTemporarilyUnavailable, .networkUnavailable, .quotaExceeded:
      return true
    default:
      return false
    }
  }

  /// Keeps [error] as the status's error and logs its code (no user text).
  func note(_ error: Error) {
    lastError = SyncRecordCodec.statusError(error)
    log.error("sync error \((error as? CKError)?.code.rawValue ?? -1, privacy: .public)")
  }
}
