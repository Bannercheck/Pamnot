import 'dart:async';
import 'package:flutter/foundation.dart';

import '../../models/task.dart';
import '../../state/app_controller.dart';
import '../meetings/meetings_controller.dart';
import 'conflict_log.dart';
import 'record_codec.dart';
import 'record_index.dart';
import 'sync_archive.dart';
import 'sync_bridge.dart';
import 'sync_inbound.dart';
import 'sync_outbound.dart';
import 'sync_record.dart';
import 'sync_saved_state.dart';
import 'sync_status.dart';
import 'zone_ref.dart';

export 'sync_status.dart';

part 'sync_controller_account.dart';
part 'sync_controller_fetch.dart';
part 'sync_controller_recovery.dart';

/// Keeps the app's records and iCloud in step through [bridge]: sends local
/// changes, applies incoming ones, and handles account changes.
///
/// Every round runs one at a time. Local changes gather for [debounce], then
/// only the slices whose revision changed are scanned and sent. Incoming
/// batches are taken until the inbox is empty; each is applied in one step
/// and acknowledged last, so a batch cut short comes again and gives the
/// same result. Nothing reaches the bridge before the app and the meetings
/// have loaded, when the bridge is not supported, while sync is off or while
/// the "new account" question waits for an answer.
class SyncController extends ChangeNotifier {
  SyncController({
    required this.app,
    required this.meetings,
    required this.bridge,
    required this.index,
    required this.conflicts,
    DateTime Function()? clock,
    this.debounce = const Duration(seconds: 2),
  }) : clock = clock ?? DateTime.now;

  final AppController app;
  final MeetingsController meetings;
  final SyncBridge bridge;
  final RecordIndex index;
  final ConflictLog conflicts;
  final DateTime Function() clock;

  /// How long local changes gather before they are sent.
  final Duration debounce;

  /// Called after incoming changes replaced tasks (Task 28), once this
  /// device has taken everything iCloud had: the first download (a new
  /// device, a new account) is the existing data and notifies nothing.
  void Function(List<TaskItem> before, List<TaskItem> after)? onTasksApplied;

  /// Called with the shared zones that disappeared (Task 27).
  void Function(List<String> removedZones)? onZonesRemoved;

  /// Whether this user shares their list [listId] with others; set by the
  /// sharing feature. Unset, no list of this user counts as shared.
  bool Function(String listId)? isListShared;

  /// Completes once the sharing feature read its share documents; set by
  /// the app (final fix F2). A batch is applied only after it: before, a
  /// list this user shares would count as unshared. When reading failed,
  /// whether a list of this user is shared is not known.
  Future<void>? sharesLoaded;
  bool _sharesKnown = true;

  /// At most this many batches are taken in one round.
  static const _maxBatches = 1000;

  late final SyncOutbox _outbox =
      SyncOutbox(app: app, meetings: meetings, bridge: bridge, index: index, saved: _saved, clock: clock);
  late final SyncInbox _inbox =
      SyncInbox(
    app: app,
    meetings: meetings,
    index: index,
    conflicts: conflicts,
    clock: clock,
    saved: _saved,
    listShared: (id) => _sharesKnown ? (isListShared?.call(id) ?? false) : null,
  );

  SyncState _state = SyncState.off;
  DateTime? _lastSync;
  int _pending = 0;
  bool _prompt = false;
  bool _running = false;
  bool _loaded = false;
  bool _purged = false;
  bool _quota = false;
  bool _disposed = false;
  bool _recoveryRead = false;
  bool _recovering = false;
  late final SyncSavedState _saved = SyncSavedState(app.store);
  Timer? _timer;
  Future<void> _tail = Future.value();

  SyncStatus get status => SyncStatus(state: _state, lastSync: _lastSync, pending: _pending);

  /// The signed-in iCloud user's record name; '' when unknown.
  String get me => _saved.me;

  /// Waiting for the answer to "upload this device's data to the new account?".
  bool get accountPrompt => _prompt;

  /// This account's data in iCloud was deleted from another device, so sync
  /// was turned off here; true until it is turned back on.
  bool get cloudDataRemoved => _saved.cloudRemoved;

  Future<void> start() => _guarded(_start);

  /// Puts back placeholders for the lists to recover (see [_SyncRecovery]),
  /// whether or not sync can start.
  Future<void> recoverLists() => _guarded(_recoverLists);

  Future<void> onResume() => _guarded(() async {
    if (_running) return _round();
    await _start();
  });

  Future<void> syncNow() => _guarded(() async {
    if (_running) await _round();
  });

  /// Sends the changes still gathering now (the app goes to the background).
  Future<void> flush() => _guarded(() async {
    _timer?.cancel();
    if (!_running) return;
    await inkReady(app);
    _outbox.collect();
    await _send(retry: true);
  });

  /// Turns sync on or off. Off keeps the data here and in iCloud.
  Future<void> setEnabled(bool enabled) async {
    app.updateSettings(app.settings.copyWith(iCloudSync: enabled));
    if (!bridge.isSupported) return _set(SyncState.unsupported);
    if (!enabled) _stop(SyncState.off);
    await _guarded(() async {
      if (enabled && app.loaded && meetings.loaded) {
        await _loadOnce();
        if (_saved.cloudRemoved) {
          _saved.cloudRemoved = false;
          await _saved.save();
          notifyListeners();
        }
      }
      await bridge.setEnabled(enabled);
      if (enabled) await _start();
    });
  }

  /// Deletes this app's data in iCloud and turns sync off; the data here
  /// stays and is all sent again when sync is turned back on. Errors reach
  /// the caller.
  Future<void> deleteCloudData() async {
    if (!bridge.isSupported) return;
    await _serial(() async {
      await _loadOnce();
      await bridge.deleteCloudData();
      app.updateSettings(app.settings.copyWith(iCloudSync: false));
      _stop(SyncState.off);
      await bridge.setEnabled(false);
      index.markAllDirty();
      // The zones are gone, with every tombstone in them.
      _saved
        ..resendAll = true
        ..left.clear()
        ..seenLeft.clear();
      await saveIndex(index);
      await _saved.save();
    });
  }

  /// Answers the "new account" question. No (the default) archives this
  /// device's data on the device and empties it, so the new account's data
  /// comes down; yes sends this device's data to the new account. Errors
  /// reach the caller and the question stays.
  Future<void> answerAccountPrompt({required bool upload}) async {
    if (!_prompt || !bridge.isSupported) return;
    await _serial(() async {
      if (!upload) {
        await archiveLocalData(app, meetings, clock());
        await clearLocalData(app, meetings);
        restartIndex(index, snapshotAll(app, meetings, null), clock());
      }
      await bridge.reset();
      if (upload) index.markAllDirty();
      _saved
        ..resendAll = true
        ..retry.clear()
        ..parked.clear()
        ..left.clear()
        ..seenLeft.clear()
        ..catchingUp.clear()
        ..caughtUp = false
        ..me = '';
      _prompt = false;
      await saveIndex(index);
      await _saved.save();
      notifyListeners();
    });
    await start();
  }

  // ------------------------------------------------------------------ rounds

  Future<void> _start() async {
    if (_disposed || !app.loaded) return;
    await _recoverLists();
    // Before the meetings are read (or when they could not be) their list
    // is empty, and comparing it with the index would delete them in iCloud.
    if (!meetings.loaded) return;
    if (!bridge.isSupported) return _set(SyncState.unsupported);
    await _loadOnce();
    if (_prompt) return;
    if (!app.settings.iCloudSync) return _stop(SyncState.off);
    if (!await _accept(await bridge.start(enabled: true))) return;
    _running = true;
    _set(SyncState.syncing);
    // Slices whose local document could not be read are not taken for
    // deletions (Final fix F5).
    _outbox.skipUnreadable(app.unreadableSlices);
    await inkReady(app);
    if (!_purged) _purged = await _outbox.purge(clock());
    _outbox.collect(all: true);
    final resend = _saved.resendAll;
    if (resend) _outbox.queue(index.dirtyKeys);
    await _send(retry: true);
    if (resend) {
      // Whatever the bridge did not take is in the retry set now.
      _saved.resendAll = false;
      await _saved.save();
    }
    await _receive();
    await _refetchLists();
    await _refresh();
  }

  /// Sends what changed, asks the engine to sync, then takes what came.
  Future<void> _round() async {
    _timer?.cancel();
    await inkReady(app);
    _outbox.collect();
    await _send(retry: true);
    await bridge.syncNow();
    await _receive();
    await _refetchLists();
    await _refresh();
  }

  Future<void> _receive() async {
    for (var i = 0; i < _maxBatches && _running && !_disposed; i++) {
      final before = _settling ? await bridge.status() : null;
      final batch = await bridge.take();
      if (batch.token.isEmpty) return _settle(before);
      if (!await _handle(batch)) return;
    }
  }

  /// Applies one batch; false when the round has to stop (account change).
  Future<bool> _handle(IncomingBatch b) async {
    switch (b.account) {
      case 'switched':
        _askAboutAccount();
        return false;
      case 'signedIn':
        if (!await _accept(await bridge.status())) return false;
        // The engine paused sending at the account event; the same user
        // (or a first sign-in) goes on.
        await bridge.start(enabled: true);
    }
    index.markSent(b.sent);
    _saved.retry
      ..removeAll(b.sent)
      ..addAll([for (final f in b.failed) f.key]);
    if (b.failed.any((f) => f.code == 'quota')) {
      _quota = true;
    } else if (b.sent.isNotEmpty) {
      _quota = false;
    }
    if (sharesLoaded case final loading?) {
      try {
        await loading;
        _sharesKnown = true;
      } on Object catch (e) {
        debugPrint('Sync: share state unknown: ${e.runtimeType}');
        _sharesKnown = false;
      }
    }
    final result = await _inbox.apply(b, collectLocal: _outbox.collect);
    _saved.catchingUp.addAll(result.newSharedZones);
    if (result.removedPrivate.isNotEmpty) {
      await _offAfterCloudRemoved(b.token, result.removedPrivate.length);
      return false;
    }
    _outbox
      ..queue(result.repush)
      ..collect();
    for (final MapEntry(:key, value: zone) in result.retombstone.entries) {
      _outbox.queueTombstone(key, zone);
    }
    // The refused records wait for the next round, not this one.
    await _send(retry: false);
    // The adopted entries (and the parked records) must be on disk before
    // the batch is acked, or a restart would push them back as fresh local
    // edits or lose them.
    await saveIndex(index);
    await _saved.save();
    await bridge.ack(b.token);
    if (result.removedShared.isNotEmpty) onZonesRemoved?.call(result.removedShared);
    final before = result.tasksBefore;
    if (before != null && _saved.caughtUp) onTasksApplied?.call(_settled(before), _settled(List.of(app.tasks)));
    if (b.account == 'signedOut') {
      _stop(SyncState.noAccount);
      return false;
    }
    return true;
  }

  Future<void> _send({required bool retry}) async {
    final failed = await _outbox.send(extra: retry ? _saved.retry.toList() : const []);
    if (retry) _saved.retry.clear();
    _saved.retry.addAll(failed);
    await _saved.save();
  }

  // ----------------------------------------------------------------- plumbing

  Future<void> _loadOnce() async {
    if (_loaded) return;
    _loaded = true;
    await index.load();
    await conflicts.load();
    await _saved.load();
    app.addListener(_onAppChanged);
    meetings.addListener(_onMeetingsChanged);
    bridge.onSignal = _onSignal;
  }

  void _onAppChanged() {
    if (_running && _outbox.hasChanges) _schedule();
  }

  void _onMeetingsChanged() {
    _outbox.meetingsChanged();
    if (_running) _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    _timer = Timer(debounce, () => unawaited(flush()));
  }

  void _onSignal(String signal) {
    if (!_running) return;
    unawaited(_guarded(() async {
      if (!_running) return;
      // The end of a fetch comes as 'status': it can settle the first download.
      if (signal == 'inbox' || !_saved.caughtUp || _saved.catchingUp.isNotEmpty) await _receive();
      await _refresh();
    }));
  }

  void _stop(SyncState state) {
    _running = false;
    _timer?.cancel();
    _set(state);
  }

  /// [notifyListeners], for the part file's extension.
  void _notify() => notifyListeners();

  void _set(SyncState state) {
    if (_state == state || _disposed) return;
    _state = state;
    notifyListeners();
  }

  /// Runs [task] after every earlier one, in call order.
  Future<T> _serial<T>(Future<T> Function() task) {
    final run = _tail.then((_) => task());
    _tail = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  /// [_serial], with a failure logged (no user text) and shown as an error;
  /// the next round tries again.
  Future<void> _guarded(Future<void> Function() task) => _serial(() async {
    try {
      await task();
    } catch (e) {
      debugPrint('Sync round failed: ${e.runtimeType}');
      if (!_disposed) _set(SyncState.error);
    }
  });

  @override
  void dispose() {
    _disposed = true;
    _running = false;
    _timer?.cancel();
    if (_loaded) {
      app.removeListener(_onAppChanged);
      meetings.removeListener(_onMeetingsChanged);
      bridge.onSignal = null;
    }
    super.dispose();
  }
}
