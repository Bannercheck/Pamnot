part of 'sync_controller.dart';

/// The account side of [SyncController]: whether sync can go on with the
/// account the engine reports, the status it reports, and stopping when this account's data in
/// iCloud was deleted from another device.
extension _SyncAccount on SyncController {
  /// Whether sync can go on with the account in [s]. A new user record
  /// name asks the "new account" question first.
  Future<bool> _accept(BridgeStatus s) async {
    switch (s.account) {
      case CloudAccount.noAccount:
        _stop(SyncState.noAccount);
        return false;
      case CloudAccount.restricted:
        _stop(SyncState.restricted);
        return false;
      case CloudAccount.unknown:
        _stop(SyncState.error);
        return false;
      case CloudAccount.available:
    }
    if (s.me.isEmpty || s.me == _saved.me) return true;
    if (_saved.me.isNotEmpty) {
      _askAboutAccount();
      return false;
    }
    _saved.me = s.me;
    await _saved.save();
    return true;
  }

  /// Reads the engine's status after a round and shows it.
  Future<void> _refresh() async {
    // Stopped during the round (sync turned off, account change): the
    // state it was stopped with stays.
    if (!_running) return;
    final s = await bridge.status();
    if (!await _accept(s)) return;
    _lastSync = s.lastSync;
    _pending = s.pending;
    _set(_quota || s.error == 'quota'
        ? SyncState.storageFull
        : s.error != null
            ? SyncState.error
            : SyncState.idle);
  }

  void _askAboutAccount() {
    _prompt = true;
    _stop(_state);
    _notify();
  }

  /// This account's data in iCloud was deleted from another device: the
  /// data here stays and sync stops here, so nothing is sent back to the
  /// empty account without the user turning it on again. The batch is
  /// acknowledged once the index and the flag are on disk.
  Future<void> _offAfterCloudRemoved(String token, int zones) async {
    _saved.cloudRemoved = true;
    app.updateSettings(app.settings.copyWith(iCloudSync: false));
    _stop(SyncState.off);
    await saveIndex(index);
    await _saved.save();
    await bridge.ack(token);
    await bridge.setEnabled(false);
    debugPrint('Sync off: $zones iCloud zones deleted elsewhere');
    _notify();
  }
}
