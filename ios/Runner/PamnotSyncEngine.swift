import CloudKit
import Foundation
import os

/// Two-way iCloud sync of the private database (design §5) with `CKSyncEngine`, for
/// `PamnotSyncPlugin`. Dart owns the data: records it pushes wait in the store's outbox until
/// iCloud has them, and what iCloud sends waits in the inbox until Dart acknowledges it.
///
/// An actor, so engine events and channel calls never run at the same time. `start`, `syncNow`,
/// `setEnabled`, `deleteCloudData` and `reset` also wait for each other (one at a time).
/// Logs carry only record keys, counts and error codes.
actor PamnotSyncEngine: CKSyncEngineDelegate {
  static let shared = PamnotSyncEngine()

  enum Failure: Error { case noAccount, notRunning, notFound, failed }

  struct Status: Sendable {
    let account: String
    let me: String
    let pending: Int
    let lastSync: Int64?
    let error: String?
  }

  private let store = PamnotSyncStore()
  private let log = Logger(subsystem: "app.pamnot", category: "sync")
  /// Created on first use: a missing iCloud entitlement must not stop the app from launching.
  private lazy var container = CKContainer(identifier: "iCloud.app.pamnot")
  private var engine: CKSyncEngine?
  /// Set by an account change: nothing is sent until Dart calls `reset` or `start`.
  private var sendingPaused = false
  private var account = "unknown"
  private var me = ""
  private var lastSync: Int64?
  private var lastError: String?
  private var signal: (@Sendable (String) -> Void)?
  private var lastOperation: Task<Void, Never>?

  /// [handler] gets "inbox" (a batch waits) or "status" (the status changed).
  func setSignal(_ handler: @escaping @Sendable (String) -> Void) {
    signal = handler
  }

  // MARK: - Channel calls

  /// Reads the account; starts the engine when [enabled] and the account is available.
  func start(enabled: Bool) async -> Status {
    _ = try? await exclusive { await self.startEngine(enabled: enabled) }
    return status()
  }

  func setEnabled(_ enabled: Bool) async {
    _ = try? await exclusive { await self.startEngine(enabled: enabled) }
  }

  func status() -> Status {
    Status(
      account: account, me: me, pending: engine?.state.pendingRecordZoneChanges.count ?? 0,
      lastSync: lastSync, error: lastError)
  }

  /// Queues [wires] to save; a zone not yet known to exist is created first.
  func push(_ wires: [SyncWire]) throws {
    let engine = try runningEngine()
    for wire in wires { try store.saveOutbox(wire) }
    queueZones(Set(wires.map(\.ref.zone)), engine: engine)
    engine.state.add(pendingRecordZoneChanges: wires.map { .saveRecord($0.ref.recordID) })
  }

  /// Deletes records for good (no tombstone).
  func erase(_ refs: [SyncRef]) throws {
    let engine = try runningEngine()
    let ids = refs.map(\.recordID)
    ids.forEach(store.removeOutbox(for:))
    engine.state.remove(pendingRecordZoneChanges: ids.map { .saveRecord($0) })
    engine.state.add(pendingRecordZoneChanges: ids.map { .deleteRecord($0) })
  }

  /// Deletes whole zones and everything still waiting to be sent into them.
  func eraseZones(_ zones: [String]) throws {
    let engine = try runningEngine()
    let names = Set(zones)
    let stale = engine.state.pendingRecordZoneChanges.filter { change in
      switch change {
      case .saveRecord(let id), .deleteRecord(let id): return names.contains(id.zoneID.zoneName)
      @unknown default: return false
      }
    }
    engine.state.remove(pendingRecordZoneChanges: stale)
    store.removeOutbox(inZones: names)
    try? store.saveKnownZones(store.knownZones().subtracting(names))
    engine.state.add(pendingDatabaseChanges: names.map { .deleteZone(SyncZone.id($0)) })
  }

  func take(max: Int) -> [String: Any] {
    store.takeInbox(limit: max)
  }

  func ack(token: String) throws {
    let found: Bool
    do { found = try store.ackInbox(token: token) } catch {
      log.error("sync ack failed")
      throw Failure.failed
    }
    guard found else { throw Failure.notFound }
  }

  func syncNow() async throws {
    try await exclusive { try await self.fetchAndSend() }
  }

  /// Deletes every Pamnot zone of the private database, then the local sync files.
  func deleteCloudData() async throws {
    try await exclusive { try await self.deleteAllZones() }
  }

  /// After an account change: the engine state, outbox, system fields and inbox are cleared.
  func reset() async throws {
    try await exclusive {
      await self.releaseEngine()
      try await self.clearLocalState()
    }
  }

  // MARK: - Operations (run one at a time)

  private func exclusive<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) async throws -> T {
    let previous = lastOperation
    let task = Task<T, Error> {
      await previous?.value
      return try await body()
    }
    lastOperation = Task { _ = try? await task.value }
    return try await task.value
  }

  private func startEngine(enabled: Bool) async {
    await refreshAccount()
    sendingPaused = false
    guard enabled, account == "available" else {
      await releaseEngine()
      return
    }
    guard engine == nil else { return }
    do {
      try store.prepare()
      let configuration = CKSyncEngine.Configuration(
        database: container.privateCloudDatabase, stateSerialization: store.loadState(), delegate: self)
      engine = CKSyncEngine(configuration)
      log.info("sync engine started")
    } catch {
      lastError = "failed"
      log.error("sync engine could not prepare its files")
    }
  }

  private func fetchAndSend() async throws {
    let engine = try runningEngine()
    do {
      try await engine.fetchChanges()
      try await engine.sendChanges()
    } catch {
      note(error)
      throw Failure.failed
    }
  }

  private func deleteAllZones() async throws {
    await refreshAccount()
    guard account == "available" else { throw Failure.noAccount }
    await releaseEngine()
    do {
      let database = container.privateCloudDatabase
      let zoneIDs = try await database.allRecordZones().map(\.zoneID)
        .filter { SyncZone.kind(of: $0.zoneName) == .privateZone }
      if !zoneIDs.isEmpty {
        let results = try await database.modifyRecordZones(saving: [], deleting: zoneIDs)
        for result in results.deleteResults.values {
          if case .failure(let error) = result, (error as? CKError)?.code != .zoneNotFound { throw error }
        }
      }
      log.info("sync deleted \(zoneIDs.count, privacy: .public) zones")
    } catch {
      note(error)
      throw Failure.failed
    }
    try clearLocalState()
  }

  private func clearLocalState() throws {
    sendingPaused = false
    lastSync = nil
    lastError = nil
    guard (try? store.reset()) != nil else {
      log.error("sync reset failed")
      throw Failure.failed
    }
  }

  private func releaseEngine() async {
    guard let running = engine else { return }
    engine = nil
    await running.cancelOperations()
    log.info("sync engine stopped")
  }

  private func refreshAccount() async {
    do {
      let status = try await container.accountStatus()
      let names: [CKAccountStatus: String] = [.available: "available", .noAccount: "noAccount", .restricted: "restricted"]
      account = names[status] ?? "unknown"
      me = ""
      if status == .available { me = try await container.userRecordID().recordName }
    } catch {
      account = "unknown"
      note(error)
    }
  }

  private func runningEngine() throws -> CKSyncEngine {
    guard account == "available" else { throw Failure.noAccount }
    guard let engine else { throw Failure.notRunning }
    return engine
  }

  /// Adds a `saveZone` for each of [zones] not known to exist and not already waiting.
  private func queueZones(_ zones: Set<String>, engine: CKSyncEngine) {
    let waiting = Set(engine.state.pendingDatabaseChanges.compactMap { change -> String? in
      if case .saveZone(let zone) = change { return zone.zoneID.zoneName }
      return nil
    })
    let missing = zones.subtracting(store.knownZones()).subtracting(waiting)
    guard !missing.isEmpty else { return }
    engine.state.add(pendingDatabaseChanges: missing.map { .saveZone(CKRecordZone(zoneID: SyncZone.id($0))) })
  }

  private func note(_ error: Error) {
    lastError = SyncRecordCodec.statusError(error)
    log.error("sync error \((error as? CKError)?.code.rawValue ?? -1, privacy: .public)")
  }

  private func emit(_ name: String) {
    signal?(name)
  }

  /// Stores a batch for Dart and tells it so.
  private func deliver(_ batch: [String: Any]) {
    guard (try? store.appendInbox(batch)) != nil else {
      lastError = "failed"
      return log.error("sync inbox write failed")
    }
    emit("inbox")
  }
}

// MARK: - CKSyncEngineDelegate

extension PamnotSyncEngine {
  func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
    // Events of an engine that was released (reset, sync off) are dropped.
    guard syncEngine === engine else { return }
    switch event {
    case .stateUpdate(let update):
      if (try? store.saveState(update.stateSerialization)) == nil { log.error("sync state write failed") }
    case .accountChange(let change):
      handleAccountChange(change)
    case .fetchedDatabaseChanges(let changes):
      let removed = changes.deletions.map(\.zoneID.zoneName).filter { SyncZone.kind(of: $0) == .privateZone }
      guard !removed.isEmpty else { return }
      try? store.saveKnownZones(store.knownZones().subtracting(removed))
      deliver(["removedZones": removed])
    case .fetchedRecordZoneChanges(let changes):
      var records: [[String: Any]] = []
      for modification in changes.modifications {
        let record = modification.record
        try? store.saveSystemFields(of: record)
        if let wire = store.incomingWire(record) { records.append(wire) }
      }
      // Deletions in iCloud only erase what Dart already dropped (old tombstones, moved records);
      // a record deleted by the user arrives above as a record marked deleted.
      changes.deletions.forEach { store.removeSystemFields(for: $0.recordID) }
      log.info("sync fetched \(records.count, privacy: .public) records")
      if !records.isEmpty { deliver(["records": records]) }
    case .sentDatabaseChanges(let sent):
      var known = store.knownZones()
      known.formUnion(sent.savedZones.map(\.zoneID.zoneName))
      known.subtract(sent.deletedZoneIDs.map(\.zoneName))
      try? store.saveKnownZones(known)
      if let failure = sent.failedZoneSaves.first { note(failure.error) }
    case .sentRecordZoneChanges(let sent):
      handleSent(sent, syncEngine: syncEngine)
    case .didFetchChanges, .didSendChanges:
      lastSync = SyncRecordCodec.milliseconds(Date())
      emit("status")
    default:
      break
    }
  }

  func nextRecordZoneChangeBatch(
    _ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine
  ) async -> CKSyncEngine.RecordZoneChangeBatch? {
    guard syncEngine === engine, !sendingPaused else { return nil }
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

  private func handleSent(_ sent: CKSyncEngine.Event.SentRecordZoneChanges, syncEngine: CKSyncEngine) {
    var sentKeys: [String] = []
    var failed: [[String: Any]] = []
    var conflicts: [[String: Any]] = []
    var retry: [CKSyncEngine.PendingRecordZoneChange] = []
    var missingZones: Set<String> = []

    for record in sent.savedRecords {
      try? store.saveSystemFields(of: record)
      store.removeOutbox(sentAs: record)
      if let ref = SyncRef(recordID: record.recordID) { sentKeys.append(ref.key) }
    }
    for failure in sent.failedRecordSaves {
      let recordID = failure.record.recordID
      switch failure.error.code {
      case .serverRecordChanged:
        // The server's version goes to Dart, which merges and pushes again. If it cannot be
        // read, this device's version is sent again on top of it: nothing is lost.
        if let server = failure.error.serverRecord, let wire = store.incomingWire(server) {
          try? store.saveSystemFields(of: server)
          store.removeOutbox(sentAs: failure.record)
          conflicts.append(wire)
        } else {
          if let server = failure.error.serverRecord { try? store.saveSystemFields(of: server) }
          retry.append(.saveRecord(recordID))
        }
      case .zoneNotFound:
        missingZones.insert(recordID.zoneID.zoneName)
        retry.append(.saveRecord(recordID))
      case .unknownItem:
        store.removeSystemFields(for: recordID)
        retry.append(.saveRecord(recordID))
      default:
        // Dart keeps the record changed and pushes it again later.
        note(failure.error)
        let code = failure.error.code == .quotaExceeded ? "quota" : "failed"
        failed.append(["key": SyncRef(recordID: recordID)?.key ?? "", "code": code])
      }
    }
    sent.deletedRecordIDs.forEach(store.removeSystemFields(for:))

    if !missingZones.isEmpty {
      try? store.saveKnownZones(store.knownZones().subtracting(missingZones))
      queueZones(missingZones, engine: syncEngine)
    }
    if !retry.isEmpty { syncEngine.state.add(pendingRecordZoneChanges: retry) }
    if failed.isEmpty && !sentKeys.isEmpty { lastError = nil }
    log.info("sync sent \(sentKeys.count, privacy: .public), failed \(failed.count, privacy: .public)")
    var batch: [String: Any] = [:]
    if !sentKeys.isEmpty { batch["sent"] = sentKeys }
    if !failed.isEmpty { batch["failed"] = failed }
    if !conflicts.isEmpty { batch["conflicts"] = conflicts }
    if !batch.isEmpty { deliver(batch) }
  }
}
