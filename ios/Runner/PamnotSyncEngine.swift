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
/// The engine's events are handled in `PamnotSyncEngineEvents.swift`; the members it uses are
/// internal rather than private for that reason only.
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

  let store = PamnotSyncStore()
  let log = Logger(subsystem: "app.pamnot", category: "sync")
  /// Created on first use: a missing iCloud entitlement must not stop the app from launching.
  private lazy var container = CKContainer(identifier: "iCloud.app.pamnot")
  var engine: CKSyncEngine?
  /// Set by an account change: nothing is sent until Dart calls `reset` or `start`.
  var sendingPaused = false
  var account = "unknown"
  var me = ""
  var lastSync: Int64?
  private var lastError: String?
  private var signal: (@Sendable (String) -> Void)?
  private var lastOperation: Task<Void, Never>?
  /// Batches the inbox could not take (a full disk), oldest first, each with what may happen only
  /// once Dart has it. Tried again before the next batch, on `take` and on `syncNow`.
  private var undelivered: [(batch: [String: Any], commit: () -> Void)] = []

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
    flushUndelivered()
    return store.takeInbox(limit: max)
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
    // Errors of this run (a failed record, a batch not stored) set it again.
    lastError = nil
    flushUndelivered()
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
    undelivered = []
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
      lastError = undelivered.isEmpty ? nil : "failed"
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
  func queueZones(_ zones: Set<String>, engine: CKSyncEngine) {
    let waiting = Set(engine.state.pendingDatabaseChanges.compactMap { change -> String? in
      if case .saveZone(let zone) = change { return zone.zoneID.zoneName }
      return nil
    })
    let missing = zones.subtracting(store.knownZones()).subtracting(waiting)
    guard !missing.isEmpty else { return }
    engine.state.add(pendingDatabaseChanges: missing.map { .saveZone(CKRecordZone(zoneID: SyncZone.id($0))) })
  }

  func note(_ error: Error) {
    lastError = SyncRecordCodec.statusError(error)
    log.error("sync error \((error as? CKError)?.code.rawValue ?? -1, privacy: .public)")
  }

  func emit(_ name: String) {
    signal?(name)
  }

  /// Stores a batch for Dart and tells it so; [commit] runs only once the batch is stored (an
  /// empty batch only waits for the ones before it). A batch that cannot be stored stays in
  /// memory, in order, and is tried again later.
  func deliver(_ batch: [String: Any], then commit: @escaping () -> Void = {}) {
    undelivered.append((batch, commit))
    flushUndelivered()
  }

  private func flushUndelivered() {
    var stored = false
    while let next = undelivered.first {
      if !next.batch.isEmpty {
        guard (try? store.appendInbox(next.batch)) != nil else {
          lastError = "failed"
          log.error("sync inbox write failed, \(self.undelivered.count, privacy: .public) batches wait")
          if stored { emit("inbox") }
          return emit("status")
        }
        stored = true
      }
      undelivered.removeFirst()
      next.commit()
    }
    if stored { emit("inbox") }
  }
}
