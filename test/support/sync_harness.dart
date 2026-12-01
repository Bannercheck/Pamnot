import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pamnot/data/store.dart';
import 'package:pamnot/features/meetings/meetings_controller.dart';
import 'package:pamnot/features/sync/conflict_log.dart';
import 'package:pamnot/features/sync/record_index.dart';
import 'package:pamnot/features/sync/sync_bridge.dart';
import 'package:pamnot/features/sync/sync_controller.dart';
import 'package:pamnot/features/sync/sync_record.dart';
import 'package:pamnot/models/settings.dart';
import 'package:pamnot/models/task.dart';
import 'package:pamnot/services/reminder_scheduler.dart';
import 'package:pamnot/state/app_controller.dart';

import 'fake_sync_bridge.dart';

/// A [FakeSyncBridge] that also logs every call in order.
class LoggingSyncBridge extends FakeSyncBridge {
  LoggingSyncBridge({super.isSupported});

  final List<String> calls = [];

  /// How many times [push] was called.
  int get pushCalls => calls.where((c) => c == 'push').length;

  /// The next [ack] throws once, as if the app stopped before it.
  bool failNextAck = false;

  @override
  set onSignal(void Function(String signal)? handler) {
    calls.add('onSignal');
    super.onSignal = handler;
  }

  @override
  Future<BridgeStatus> start({required bool enabled}) {
    calls.add('start');
    return super.start(enabled: enabled);
  }

  @override
  Future<BridgeStatus> status() {
    calls.add('status');
    return super.status();
  }

  @override
  Future<void> push(List<SyncRecord> records) {
    calls.add('push');
    return super.push(records);
  }

  @override
  Future<void> erase(List<RecordRef> refs) {
    calls.add('erase');
    return super.erase(refs);
  }

  @override
  Future<IncomingBatch> take({int max = 200}) {
    calls.add('take');
    return super.take(max: max);
  }

  @override
  Future<void> ack(String token) {
    calls.add('ack');
    if (failNextAck) {
      failNextAck = false;
      throw StateError('stopped');
    }
    return super.ack(token);
  }

  @override
  Future<void> syncNow() {
    calls.add('syncNow');
    return super.syncNow();
  }

  @override
  Future<void> setEnabled(bool enabled) {
    calls.add('setEnabled');
    return super.setEnabled(enabled);
  }

  @override
  Future<void> deleteCloudData() {
    calls.add('deleteCloudData');
    return super.deleteCloudData();
  }

  @override
  Future<void> reset() {
    calls.add('reset');
    return super.reset();
  }

  @override
  Future<void> refetch(List<RecordRef> refs) {
    calls.add('refetch');
    return super.refetch(refs);
  }
}

final created = DateTime.utc(2026, 11, 1, 8);

/// One device: its store, controllers, sync index and bridge.
class Device {
  Device._(this.store, this.bridge, this.clock);

  final MemoryStore store;
  final LoggingSyncBridge bridge;
  final DateTime Function() clock;
  late AppController app;
  late MeetingsController meetings;
  late SyncController sync;
  int appNotifications = 0;

  static final settingsDoc = jsonEncode(const AppSettings(language: AppLanguage.tr, seeded: true).toJson());

  static Future<Device> boot({
    required DateTime Function() clock,
    MemoryStore? store,
    LoggingSyncBridge? bridge,
    Duration debounce = const Duration(milliseconds: 40),
  }) async {
    final d = Device._(store ?? MemoryStore({'settings': settingsDoc}), bridge ?? LoggingSyncBridge(), clock);
    d.app = AppController(store: d.store, scheduler: NoopScheduler(), clock: clock, saveDelay: Duration.zero)
      ..addListener(() => d.appNotifications++);
    await d.app.load();
    d.meetings = MeetingsController(store: d.store, now: clock);
    await d.meetings.load();
    d.sync = d.newSync(debounce: debounce);
    return d;
  }

  /// A fresh sync controller over the same store, as after a restart.
  SyncController newSync({Duration debounce = const Duration(milliseconds: 40)}) => SyncController(
    app: app,
    meetings: meetings,
    bridge: bridge,
    index: RecordIndex(store, now: clock),
    conflicts: ConflictLog(store),
    clock: clock,
    debounce: debounce,
  );

  TaskItem addTask(String id, {String listId = 'work', String? title}) {
    final t = TaskItem(id: id, title: title ?? 'Görev $id', createdAt: created, listId: listId);
    app.upsertTask(t);
    return t;
  }

  /// Waits past the debounce so the gathered changes go out.
  Future<void> settle([Duration d = const Duration(milliseconds: 120)]) => Future<void>.delayed(d);

  void dispose() {
    sync.dispose();
    meetings.dispose();
    app.dispose();
  }
}

/// The records of [pushed] as a batch another device would take.
IncomingBatch batchOf(String token, Iterable<SyncRecord> pushed, {List<String> sent = const []}) =>
    IncomingBatch(token: token, records: [for (final r in pushed) r.toWire()], sent: sent);

/// Points path_provider's temporary and cache directories at [dir].
void mockPathProvider(Directory dir) {
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  messenger.setMockMethodCallHandler(channel, (call) async => switch (call.method) {
    'getTemporaryDirectory' => '${dir.path}/tmp',
    'getApplicationCacheDirectory' => '${dir.path}/cache',
    _ => null,
  });
}

void clearPathProvider() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
  const MethodChannel('plugins.flutter.io/path_provider'),
  null,
);
