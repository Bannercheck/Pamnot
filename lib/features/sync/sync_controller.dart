import 'package:flutter/foundation.dart';

import '../../models/task.dart';
import '../../state/app_controller.dart';
import '../meetings/meetings_controller.dart';
import 'conflict_log.dart';
import 'record_index.dart';
import 'sync_bridge.dart';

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

/// Keeps the app's records and iCloud in step through [bridge]: sends local
/// changes, applies incoming ones, and handles account changes.
///
/// Skeleton: Task 23 fills it in. Until then sync is always [SyncState.off]
/// and nothing calls the bridge.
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

  /// Called after incoming changes replaced tasks (Task 28).
  void Function(List<TaskItem> before, List<TaskItem> after)? onTasksApplied;

  /// Called with the shared zones that disappeared (Task 27).
  void Function(List<String> removedZones)? onZonesRemoved;

  SyncStatus get status => const SyncStatus(state: SyncState.off);

  /// The signed-in iCloud user's record name; '' when unknown.
  String get me => '';

  /// Waiting for the answer to "upload this device's data to the new account?".
  bool get accountPrompt => false;

  Future<void> start() async {}

  Future<void> onResume() async {}

  Future<void> syncNow() async {}

  Future<void> setEnabled(bool enabled) async {}

  Future<void> deleteCloudData() async {}

  Future<void> answerAccountPrompt({required bool upload}) async {}
}
