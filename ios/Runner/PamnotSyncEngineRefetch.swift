import CloudKit
import Foundation
import os

// MARK: - Refetch (lib/features/sync/sync_controller_recovery.dart)

/// Reading given records again, whatever the engines have seen: after the lists document could not
/// be read, the lists come back as placeholders and their real records are asked for again.
extension PamnotSyncEngine {
  /// Reads [refs] from iCloud (records of `shared:` zones from the shared database) and hands the
  /// ones found to Dart as an ordinary incoming batch; a record not found, or one that could not
  /// be read, is skipped. Runs one at a time with the other operations.
  func refetch(_ refs: [SyncRef]) async throws {
    try await exclusive { try await self.refetchRecords(refs) }
  }

  private func refetchRecords(_ refs: [SyncRef]) async throws {
    let engine = try runningEngine()
    let sharedRefs = refs.filter { $0.isShared }
    let privateRefs = refs.filter { !$0.isShared }
    var sharedEngine: CKSyncEngine?
    if !sharedRefs.isEmpty { sharedEngine = try runningSharedEngine() }
    do {
      let own = try await readRecords(privateRefs, in: container.privateCloudDatabase)
      if !own.isEmpty { deliverFetched(own, deleted: [], syncEngine: engine) }
      if let sharedEngine {
        let shared = try await readRecords(sharedRefs, in: container.sharedCloudDatabase)
        if !shared.isEmpty { deliverFetched(shared, deleted: [], syncEngine: sharedEngine) }
      }
    } catch {
      note(error)
      throw Failure.failed
    }
    log.info("sync refetched \(refs.count, privacy: .public) records")
  }

  /// The records of [refs] that [database] has; each result is checked on its own.
  private func readRecords(_ refs: [SyncRef], in database: CKDatabase) async throws -> [CKRecord] {
    guard !refs.isEmpty else { return [] }
    let ids: [CKRecord.ID] = refs.map { $0.recordID }
    let results: [CKRecord.ID: Result<CKRecord, Error>] = try await database.records(for: ids)
    var found: [CKRecord] = []
    for (_, result) in results {
      switch result {
      case .success(let record): found.append(record)
      case .failure: continue
      }
    }
    return found
  }
}
