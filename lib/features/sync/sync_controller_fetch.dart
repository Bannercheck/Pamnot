part of 'sync_controller.dart';

/// When incoming tasks are news (Task 28, Final fix F3): not during the
/// first download of an account, nor of a share just accepted.
extension _SyncFetch on SyncController {
  /// The inbox ran empty. Once the engine has finished a fetch and is not
  /// fetching, everything iCloud had is here: from then on incoming tasks
  /// are news (Final fix F3). An empty inbox alone is not enough: the
  /// engine starts fetching after `start` returns.
  Future<void> _settle() async {
    if (_saved.caughtUp && _saved.catchingUp.isEmpty) return;
    final s = await bridge.status();
    if (!s.initialFetchDone || s.fetching) return;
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
