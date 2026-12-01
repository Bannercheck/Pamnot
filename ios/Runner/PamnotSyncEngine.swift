import CloudKit
import Foundation
import os

/// Two-way iCloud sync (design §5) with `CKSyncEngine`, for `PamnotSyncPlugin`: one engine for
/// the private database and one, with the same delegate code, for the shared database (lists
/// other people shared with this user, zones `shared:<owner>:list-<id>`). Dart owns the data:
/// records it pushes wait in the store's outbox until iCloud has them, and what iCloud sends
/// waits in the inbox until Dart acknowledges it.
///
/// An actor, so engine events and channel calls never run at the same time. `start`, `syncNow`,
/// `setEnabled`, `deleteCloudData` and `reset` also wait for each other (one at a time).
/// Logs carry only record keys, counts and error codes.
/// The engine's events are handled in `PamnotSyncEngineEvents.swift` and the sharing calls in
/// `PamnotSyncEngineSharing.swift`; the members they use are internal rather than private for
/// that reason only.
actor PamnotSyncEngine: CKSyncEngineDelegate {
  static let shared = PamnotSyncEngine()

  enum Failure: Error { case noAccount, notRunning, notFound, failed }

  struct Status: Sendable {
    let account: String
    let me: String
    let pending: Int
    let lastSync: Int64?
    let error: String?
    /// Every running engine finished a fetch since it started.
    let initialFetchDone: Bool
    /// An engine is fetching now.
    let fetching: Bool
  }

  let store = PamnotSyncStore()
  let log = Logger(subsystem: "app.pamnot", category: "sync")
  /// Created on first use: a missing iCloud entitlement must not stop the app from launching.
  lazy var container = CKContainer(identifier: "iCloud.app.pamnot")
  var engine: CKSyncEngine?
  /// The shared database's engine; runs exactly when [engine] does. No zone is ever created in
  /// the shared database: its zones belong to the people who shared them.
  var sharedEngine: CKSyncEngine?
  /// Set by an account change: nothing is sent until Dart calls `reset` or `start`. Kept on disk
  /// so a background run after a relaunch does not send either.
  var sendingPaused = false {
    didSet { saveBackgroundFlags() }
  }
  /// Whether the user turned sync on (Dart's `start`/`setEnabled`). Kept on disk for the
  /// background paths, which run without Dart.
  private lazy var syncEnabled = store.backgroundFlags().enabled
  /// Batches stored in the inbox since launch; a silent push compares it to answer `.newData`.
  private(set) var storedBatches = 0
  var account = "unknown"
  var me = ""
  var lastSync: Int64?
  var lastError: String?
  /// The engines that finished a fetch since they started, and those fetching now (by identity).
  var fetchedEngines: Set<ObjectIdentifier> = []
  var fetchingEngines: Set<ObjectIdentifier> = []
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
    let running = [engine, sharedEngine].compactMap { $0 }
    // A batch still waiting to be stored is not in the inbox yet.
    let fetchedAll = !running.isEmpty && undelivered.isEmpty
      && running.allSatisfy { fetchedEngines.contains(ObjectIdentifier($0)) }
    return Status(
      account: account, me: me,
      pending: (engine?.state.pendingRecordZoneChanges.count ?? 0)
        + (sharedEngine?.state.pendingRecordZoneChanges.count ?? 0),
      lastSync: lastSync, error: lastError,
      initialFetchDone: fetchedAll, fetching: !fetchingEngines.isEmpty)
  }

  /// Queues [wires] to save; a private zone not yet known to exist is created first. Records of
  /// `shared:` zones go to the shared database's engine.
  func push(_ wires: [SyncWire]) throws {
    let engine = try runningEngine()
    let own = wires.filter { !$0.ref.isShared }
    let shared = wires.filter(\.ref.isShared)
    let sharedEngine = shared.isEmpty ? nil : try runningSharedEngine()
    for wire in wires { try store.saveOutbox(wire) }
    queueZones(Set(own.map(\.ref.zone)), engine: engine)
    engine.state.add(pendingRecordZoneChanges: own.map { .saveRecord($0.ref.recordID) })
    sharedEngine?.state.add(pendingRecordZoneChanges: shared.map { .saveRecord($0.ref.recordID) })
  }

  /// Deletes records for good (no tombstone), each in its own database.
  func erase(_ refs: [SyncRef]) throws {
    let engine = try runningEngine()
    let shared = refs.filter(\.isShared)
    let sharedEngine = shared.isEmpty ? nil : try runningSharedEngine()
    let groups: [(CKSyncEngine?, [SyncRef])] = [(engine, refs.filter { !$0.isShared }), (sharedEngine, shared)]
    for (target, group) in groups {
      guard let target, !group.isEmpty else { continue }
      let ids = group.map(\.recordID)
      ids.forEach(store.removeOutbox(for:))
      target.state.remove(pendingRecordZoneChanges: ids.map { .saveRecord($0) })
      target.state.add(pendingRecordZoneChanges: ids.map { .deleteRecord($0) })
    }
  }

  /// Deletes whole zones of the private database and everything still waiting to be sent into
  /// them. (A shared zone is left through `leaveSharedZone`.)
  func eraseZones(_ zones: [String]) throws {
    let engine = try runningEngine()
    let names = Set(zones)
    dropPending(inZones: names, engine: engine)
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

  // MARK: - Background (PamnotSyncBackground, no Dart)

  func isSyncEnabled() -> Bool {
    syncEnabled
  }

  /// Fetches what iCloud has into the inbox. False when sync is off (nothing touches the
  /// network), there is no account, or the fetch failed or was cancelled.
  func fetchNow() async -> Bool {
    await inBackground { engine in try await engine.fetchChanges() }
  }

  /// Sends what waits in the outbox (nothing while an account change waits for Dart).
  func sendNow() async -> Bool {
    await inBackground { engine in try await engine.sendChanges() }
  }

  /// Cancelling the calling task cancels the engine's operations, so an expiring background task
  /// ends quickly.
  private func inBackground(_ work: @escaping @Sendable (CKSyncEngine) async throws -> Void) async -> Bool {
    await withTaskCancellationHandler {
      (try? await exclusive { await self.runInBackground(work) }) ?? false
    } onCancel: {
      Task { await self.cancelOperations() }
    }
  }

  private func runInBackground(_ work: @escaping @Sendable (CKSyncEngine) async throws -> Void) async -> Bool {
    guard syncEnabled else { return false }
    if engine == nil {
      await refreshAccount()
      // Unlike `start`, an account change still waiting for Dart keeps sending paused.
      sendingPaused = store.backgroundFlags().sendingPaused
      await openEngine()
    }
    guard let engine, account == "available" else { return false }
    lastError = nil
    flushUndelivered()
    do {
      try await work(engine)
      if let sharedEngine { try await work(sharedEngine) }
      return true
    } catch {
      if !(error is CancellationError), (error as? CKError)?.code != .operationCancelled { note(error) }
      return false
    }
  }

  private func cancelOperations() async {
    await engine?.cancelOperations()
    await sharedEngine?.cancelOperations()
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

  func exclusive<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) async throws -> T {
    let previous = lastOperation
    let task = Task<T, Error> {
      await previous?.value
      return try await body()
    }
    lastOperation = Task { _ = try? await task.value }
    return try await task.value
  }

  private func startEngine(enabled: Bool) async {
    syncEnabled = enabled
    await refreshAccount()
    sendingPaused = false  // Also saves `syncEnabled` to disk.
    guard enabled else {
      await releaseEngine()
      return
    }
    await openEngine()
  }

  /// Starts the engine when the account is available; releases it otherwise.
  private func openEngine() async {
    guard account == "available" else {
      await releaseEngine()
      return
    }
    guard engine == nil else { return }
    do {
      try store.prepare()
      engine = CKSyncEngine(CKSyncEngine.Configuration(
        database: container.privateCloudDatabase, stateSerialization: store.loadState(shared: false),
        delegate: self))
      sharedEngine = CKSyncEngine(CKSyncEngine.Configuration(
        database: container.sharedCloudDatabase, stateSerialization: store.loadState(shared: true),
        delegate: self))
      log.info("sync engines started")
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
      if let sharedEngine {
        try await sharedEngine.fetchChanges()
        try await sharedEngine.sendChanges()
      }
    } catch {
      // A fetch cut short ends no `didFetchChanges`: it is not running any more.
      fetchingEngines.removeAll()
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
    let running = [engine, sharedEngine].compactMap { $0 }
    fetchedEngines.removeAll()
    fetchingEngines.removeAll()
    guard !running.isEmpty else { return }
    engine = nil
    sharedEngine = nil
    for stopped in running { await stopped.cancelOperations() }
    log.info("sync engines stopped")
  }

  func refreshAccount() async {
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

  private func runningSharedEngine() throws -> CKSyncEngine {
    guard account == "available" else { throw Failure.noAccount }
    guard let sharedEngine else { throw Failure.notRunning }
    return sharedEngine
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

  private func saveBackgroundFlags() {
    let flags = PamnotSyncStore.BackgroundFlags(enabled: syncEnabled, sendingPaused: sendingPaused)
    guard (try? store.saveBackgroundFlags(flags)) != nil else {
      return log.error("sync background flags not saved")
    }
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
        storedBatches += 1
      }
      undelivered.removeFirst()
      next.commit()
    }
    if stored { emit("inbox") }
  }
}
