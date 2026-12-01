import CloudKit
import Foundation
import os

// MARK: - Sharing (PamnotSharePlugin)

/// What list sharing asks of the sync engine: fetching the shared database after an invitation
/// was accepted, and leaving a shared list. Both run one at a time with the other operations.
extension PamnotSyncEngine {
  /// After an invitation was accepted: fetches the shared database, so the new list arrives.
  /// Nothing happens while sync is off or there is no account.
  func fetchShared() async {
    _ = try? await exclusive {
      guard let engine = await self.sharedEngine else { return }
      do { try await engine.fetchChanges() } catch { await self.note(error) }
    }
  }

  /// Leaves the shared [zone] (`shared:<owner>:list-<id>`): deletes it from this user's shared
  /// database, which removes only this user from the share; the owner's data stays. Its waiting
  /// records are dropped and Dart is told the zone is gone.
  func leaveSharedZone(_ zone: String) async throws {
    try await exclusive { try await self.removeSharedZone(zone) }
  }

  private func removeSharedZone(_ zone: String) async throws {
    guard SyncZone.kind(of: zone) == .shared else { throw Failure.failed }
    await refreshAccount()
    guard account == "available" else { throw Failure.noAccount }
    let zoneID = SyncZone.id(zone)
    do {
      let results = try await container.sharedCloudDatabase.modifyRecordZones(saving: [], deleting: [zoneID])
      for result in results.deleteResults.values {
        if case .failure(let error) = result, (error as? CKError)?.code != .zoneNotFound { throw error }
      }
    } catch {
      note(error)
      throw Failure.failed
    }
    log.info("sync left a shared zone")
    if let sharedEngine { dropPending(inZones: [zone], engine: sharedEngine) }
    store.removeOutbox(inZones: [zone])
    deliver(["removedZones": [zone]])
  }

  /// Removes the waiting changes of [zones] (wire names) from [engine].
  func dropPending(inZones zones: Set<String>, engine: CKSyncEngine) {
    let stale = engine.state.pendingRecordZoneChanges.filter { change in
      switch change {
      case .saveRecord(let id), .deleteRecord(let id): return zones.contains(SyncZone.name(of: id.zoneID))
      @unknown default: return false
      }
    }
    engine.state.remove(pendingRecordZoneChanges: stale)
  }
}
