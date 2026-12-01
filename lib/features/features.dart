import 'package:flutter/widgets.dart';

import '../state/app_controller.dart';
import '../state/app_scope.dart';
import 'calendar/calendar_view_controller.dart';
import 'meetings/meeting_engine.dart';
import 'meetings/meetings_controller.dart';
import 'sharing/groups_store.dart';
import 'sharing/share_bridge.dart';
import 'sharing/share_controller.dart';
import 'sync/conflict_log.dart';
import 'sync/record_index.dart';
import 'sync/sync_bridge.dart';
import 'sync/sync_controller.dart';

/// The v3 features (calendar, meetings, sync, sharing) next to the
/// [AppController]. Feature state lives here, never in the controller.
///
/// Later milestones add optional named bridge parameters to the constructor;
/// an omitted bridge falls back to its in-memory `No…` implementation. Only
/// `main.dart` passes the real platform bridges.
class Features {
  Features({required this.app, MeetingEngine? meetingEngine, SyncBridge? syncBridge, ShareBridge? shareBridge})
    : meetingEngine = meetingEngine ?? NoMeetingEngine(),
      syncBridge = syncBridge ?? NoSyncBridge(),
      shareBridge = shareBridge ?? NoShareBridge();

  final AppController app;

  /// The native meeting transcriber.
  final MeetingEngine meetingEngine;

  /// The meeting notes, kept in the app's store.
  late final MeetingsController meetings = MeetingsController(store: app.store, now: app.now);

  /// The native iCloud sync engine.
  final SyncBridge syncBridge;

  /// iCloud sync of the app's records and the meetings, with its own sync
  /// index and conflict copies in the app's store.
  late final SyncController sync = SyncController(
    app: app,
    meetings: meetings,
    bridge: syncBridge,
    index: RecordIndex(app.store, now: app.now),
    conflicts: ConflictLog(app.store),
    clock: app.now,
  );

  /// The native list sharing.
  final ShareBridge shareBridge;

  /// The share groups, on this device only.
  late final GroupsStore groups = GroupsStore(app.store);

  /// Which lists are shared and with whom.
  late final ShareController shares = ShareController(app: app, sync: sync, bridge: shareBridge, store: app.store);

  /// The calendar page's state, created on first use.
  late final CalendarViewController calendar = CalendarViewController(app);

  /// No platform bridges; everything runs in memory.
  static Features local(AppController app) => Features(app: app);

  static final _fallback = Expando<Features>('Features.local');

  /// The [Features.local] kept for [app], created once.
  static Features _localFor(AppController app) => _fallback[app] ??= local(app);

  /// Reads the feature documents. Called after `runApp`, without awaiting,
  /// so it never delays the first frame.
  Future<void> load() async {
    await groups.load();
    await shares.load();
  }

  /// The nearest [FeaturesScope]; without one, the [Features.local] kept for
  /// the [AppScope]'s controller, the same instance every time.
  static Features of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<FeaturesScope>()?.features ?? _localFor(AppScope.of(context));
}

/// Gives the widget tree the [Features].
class FeaturesScope extends InheritedWidget {
  const FeaturesScope({super.key, required this.features, required super.child});

  final Features features;

  @override
  bool updateShouldNotify(FeaturesScope oldWidget) => !identical(features, oldWidget.features);
}
