part of 'sync_controller.dart';

/// When incoming tasks are news (Task 28, Final fix F3): not during the
/// first download of an account, nor of a share just accepted.
extension _SyncFetch on SyncController {
  /// Whether the first download is still to be confirmed; then [_receive]
  /// reads the status before each take.
  bool get _settling => !_saved.caughtUp || _saved.catchingUp.isNotEmpty;

  /// The inbox ran empty. When the engine had finished a fetch and was not
  /// fetching ([before], read before the empty take), everything iCloud had
  /// is here: from then on incoming tasks are news (Final fix F3). An empty
  /// inbox alone is not enough: the engine starts fetching after `start`
  /// returns. A status read after the take could see a fetch that ended
  /// while the take was answered, with its last batch still unread (Final
  /// fix F2).
  Future<void> _settle(BridgeStatus? before) async {
    if (before == null || !_settling) return;
    if (!before.initialFetchDone || before.fetching) return;
    _saved
      ..caughtUp = true
      ..catchingUp.clear();
    await _saved.save();
  }

  /// [tasks] without those of the shared lists still coming down.
  List<TaskItem> _settled(List<TaskItem> tasks) {
    final zones = _saved.catchingUp;
    if (zones.isEmpty) return tasks;
    return [
      for (final t in tasks)
        if (!zones.contains(ZoneRef.forList(t.listId).toString())) t,
    ];
  }
}
