/// Where iCloud sync stands, as Settings shows it.
enum SyncState { off, unsupported, noAccount, restricted, storageFull, syncing, idle, error }

class SyncStatus {
  const SyncStatus({required this.state, this.lastSync, this.pending = 0});

  final SyncState state;

  /// The last successful exchange with iCloud (UTC).
  final DateTime? lastSync;

  /// Changes waiting to be sent.
  final int pending;
}
