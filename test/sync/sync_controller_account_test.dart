import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:pamnot/data/store.dart';
import 'package:pamnot/features/meetings/meeting.dart';
import 'package:pamnot/features/meetings/meetings_controller.dart';
import 'package:pamnot/features/sync/conflict_log.dart';
import 'package:pamnot/features/sync/record_index.dart';
import 'package:pamnot/features/sync/sync_archives.dart';
import 'package:pamnot/features/sync/sync_bridge.dart';
import 'package:pamnot/features/sync/sync_controller.dart';
import 'package:pamnot/features/sync/sync_record.dart';
import 'package:pamnot/features/sync/zone_ref.dart';
import 'package:pamnot/models/ink.dart';
import 'package:pamnot/models/note.dart';
import 'package:pamnot/models/task.dart';
import 'package:pamnot/models/task_list.dart';
import 'package:pamnot/services/reminder_scheduler.dart';
import 'package:pamnot/state/app_controller.dart';

import '../support/sync_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => initializeDateFormatting());

  var clock = DateTime.utc(2026, 11, 27, 12);
  DateTime now() => clock;
  late Directory files;
  final devices = <Device>[];
  final savedPrint = debugPrint;

  setUp(() {
    clock = DateTime.utc(2026, 11, 27, 12);
    files = Directory.systemTemp.createTempSync('pamnot_sync');
    Directory('${files.path}/tmp').createSync();
    Directory('${files.path}/cache').createSync();
    mockPathProvider(files);
    debugPrint = (String? m, {int? wrapWidth}) {};
  });

  tearDown(() {
    debugPrint = savedPrint;
    for (final d in devices) {
      d.dispose();
    }
    devices.clear();
    clearPathProvider();
    files.deleteSync(recursive: true);
  });

  Future<Device> boot({LoggingSyncBridge? bridge}) async {
    final d = await Device.boot(clock: now, bridge: bridge);
    devices.add(d);
    return d;
  }

  Set<String> keys(Iterable<SyncRecord> rs) => {for (final r in rs) r.key};

  SyncRecord sharedList(String owner, String id) => SyncRecord(
    type: RecordType.list,
    id: id,
    zone: ZoneRef.shared(owner, 'list-$id'),
    updatedAt: created,
    payload: TaskList(id: id, name: 'Ortak').toJson(),
  );

  SyncRecord sharedTask(String owner, String listId, String id) => SyncRecord(
    type: RecordType.task,
    id: id,
    zone: ZoneRef.shared(owner, 'list-$listId'),
    updatedAt: created,
    payload: TaskItem(id: id, title: 'Ortak görev', createdAt: created, listId: listId).toJson(),
  );

  // Final fix (F3): a private zone deleted elsewhere removes nothing here;
  // the index forgets it and sync turns off on this device.
  test('özel bölge silinince liste ve görevler yerelde kalır; dizin o bölgeyi unutur; push yok', () async {
    final d = await boot();
    d.addTask('clean');
    d.addTask('dirty');
    d.addTask('other', listId: 'home');
    await d.sync.start();
    d.bridge.inbox.add(const IncomingBatch(token: 't0', sent: ['task:clean', 'list:work']));
    await d.sync.syncNow();
    d.bridge.pushed.clear();

    d.bridge.inbox.add(const IncomingBatch(token: 't1', removedZones: ['list-work']));
    await d.sync.syncNow();
    await d.settle();
    expect(d.app.lists.map((l) => l.id), contains('work'));
    expect(d.app.tasks.map((t) => t.id).toSet(), {'clean', 'dirty', 'other'});
    expect(d.app.tasks.firstWhere((t) => t.id == 'dirty').listId, 'work');
    expect(d.bridge.pushed, isEmpty);
    expect(d.bridge.erased, isEmpty);
    expect(d.sync.index['task:clean'], isNull);
    expect(d.sync.index['list:work'], isNull);
    expect(d.app.settings.iCloudSync, isFalse);
  });

  test('paylaşılan bölge silinince liste ve görevleri kalkar, silme işareti push edilmez, onZonesRemoved çağrılır', () async {
    final d = await boot();
    await d.sync.start();
    d.bridge.inbox.add(batchOf('t1', [sharedList('own1', 'L1'), sharedTask('own1', 'L1', 'st1')]));
    await d.sync.syncNow();
    expect(d.app.lists.map((l) => l.id), contains('shared:own1:L1'));
    expect(d.app.tasks.single.listId, 'shared:own1:L1');
    // A task added here and not yet sent goes too: the list is gone.
    d.addTask('mine', listId: 'shared:own1:L1');
    await d.settle();
    d.bridge.pushed.clear();

    final removed = <List<String>>[];
    d.sync.onZonesRemoved = removed.add;
    d.bridge.inbox.add(const IncomingBatch(token: 't2', removedZones: ['shared:own1:list-L1']));
    await d.sync.syncNow();
    await d.settle();
    expect(d.app.lists.map((l) => l.id), isNot(contains('shared:own1:L1')));
    expect(d.app.tasks, isEmpty);
    expect(d.bridge.pushed, isEmpty);
    expect(d.bridge.erased, isEmpty);
    expect(removed, [
      ['shared:own1:list-L1'],
    ]);
    expect(d.sync.index['list:shared:own1:L1'], isNull);
    expect(d.sync.index['task:st1'], isNull);
    expect(d.sync.index['task:mine'], isNull);
  });

  test('paylaşılan listenin yerelden kalkması silme işareti olarak push edilmez', () async {
    final d = await boot();
    await d.sync.start();
    d.bridge.inbox.add(batchOf('t1', [sharedList('own1', 'L1')]));
    await d.sync.syncNow();
    d.bridge.pushed.clear();
    d.app.deleteList('shared:own1:L1');
    await d.settle();
    expect(d.bridge.pushed.where((r) => r.type == RecordType.list), isEmpty);
  });

  test('gelen görevler onTasksApplied ile önce / sonra verilir', () async {
    final d = await boot();
    d.addTask('a1');
    await d.sync.start();
    final calls = <String>[];
    d.sync.onTasksApplied = (before, after) => calls.add('${before.map((t) => t.id).join(',')}>${after.map((t) => t.id).join(',')}');
    d.bridge.inbox.add(batchOf('t1', [
      SyncRecord(
        type: RecordType.task,
        id: 'r1',
        zone: const ZoneRef.private('list-work'),
        updatedAt: created,
        payload: TaskItem(id: 'r1', title: 'Uzak', createdAt: created, listId: 'work').toJson(),
      ),
    ]));
    await d.sync.syncNow();
    expect(calls, ['a1>a1,r1']);
  });

  test('signedOut: noAccount, yerel veri duruyor, push yok', () async {
    final d = await boot();
    d.addTask('a1');
    await d.sync.start();
    d.bridge.inbox.add(const IncomingBatch(token: 't1', account: 'signedOut'));
    d.bridge.statusValue = const BridgeStatus(account: CloudAccount.noAccount);
    await d.sync.syncNow();
    expect(d.sync.status.state, SyncState.noAccount);
    expect(d.app.tasks.single.id, 'a1');
    d.bridge.pushed.clear();
    d.addTask('a2');
    await d.settle();
    expect(d.bridge.pushed, isEmpty);

    // Starting without an account sends nothing either.
    d.sync.dispose();
    d.sync = d.newSync();
    await d.sync.start();
    expect(d.sync.status.state, SyncState.noAccount);
    expect(d.bridge.pushed, isEmpty);
  });

  Future<Device> switchedDevice() async {
    final d = await boot();
    d.addTask('a1');
    d.app.upsertNote(
      Note(
        id: 'n1',
        title: 'Not',
        body: 'b',
        ink: [InkStroke(data: Float32List.fromList([1, 2, 0.5, 0]), color: 0xff000000, width: 2)],
        createdAt: created,
        updatedAt: created,
      ),
      inkChanged: true,
    );
    d.meetings.applyRemote([Meeting(id: 'm1', title: 'T', startedAt: created, locale: 'tr_TR', updatedAt: created)], {});
    await d.sync.start();
    expect(d.sync.me, '_me');
    d.bridge.statusValue = const BridgeStatus(account: CloudAccount.available, me: '_other');
    d.bridge.inbox.add(IncomingBatch(
      token: 't1',
      account: 'switched',
      records: [
        SyncRecord(
          type: RecordType.task,
          id: 'new1',
          zone: const ZoneRef.private('list-work'),
          updatedAt: created,
          payload: TaskItem(id: 'new1', title: 'Yeni hesap', createdAt: created, listId: 'work').toJson(),
        ).toWire(),
      ],
    ));
    await d.sync.syncNow();
    expect(d.sync.accountPrompt, isTrue);
    // Nothing is applied or sent until the answer.
    expect(d.app.tasks.map((t) => t.id), ['a1']);
    d.bridge.pushed.clear();
    d.addTask('a2');
    await d.settle();
    expect(d.bridge.pushed, isEmpty);
    expect(d.bridge.acked, isEmpty);
    return d;
  }

  test('switched + upload false: arşiv belgeleri yazılır, yerel veri boşalır (varsayılan listeler kalır), reset çağrılır',
      () async {
    final d = await switchedDevice();
    await d.app.flush();
    await d.meetings.flush();
    final docs = {
      for (final k in ['notes', 'tasks', 'reminders', 'habits', 'lists', 'meetings', 'ink_n1']) k: await d.store.read(k),
    };
    expect(docs['tasks'], isNotNull);
    expect(docs['ink_n1'], isNotNull);
    expect(docs['meetings'], isNotNull);
    d.bridge.pushed.clear();

    await d.sync.answerAccountPrompt(upload: false);
    expect(d.sync.accountPrompt, isFalse);
    expect(d.bridge.resets, 1);
    const stamp = 'archive_20261127120000_';
    for (final MapEntry(:key, :value) in docs.entries) {
      expect(await d.store.read('$stamp$key'), value, reason: key);
    }
    expect(jsonDecode((await d.store.read('${stamp}meetings'))!), isA<Map>());
    expect(d.app.tasks, isEmpty);
    expect(d.app.notes, isEmpty);
    expect(d.meetings.meetings, isEmpty);
    expect(d.app.lists.map((l) => l.id).toSet(), {'personal', 'work', 'school', 'shopping', 'home'});
    expect(d.sync.me, '_other');
    expect(d.sync.index.migrated, isTrue);
    // Only the ready-made lists go up, dated so any real edit wins.
    expect(d.bridge.pushed.every((r) => r.type == RecordType.list && r.updatedAt == RecordIndex.pristineTime), isTrue);
    expect(d.bridge.pushed.where((r) => r.deleted), isEmpty);
    await d.app.flush();
    expect(await d.store.read('ink_n1'), isNull);
  });

  test('Final fix (F7): Hayır arşivi listelenir; geri yükleme öğeleri yeni yerel değişiklik olarak ekler ve yeni hesaba gönderir; daha yeni yerel sürüm ezilmez; Sil belgeleri kaldırır',
      () async {
    final d = await switchedDevice();
    await d.sync.answerAccountPrompt(upload: false);
    final archives = SyncArchives(d.store);
    final entry = (await archives.load()).single;
    expect(entry.stamp, '20261127120000');
    expect(entry.count('tasks'), 2);
    expect(entry.count('notes'), 1);
    expect(entry.count('meetings'), 1);
    expect(entry.keys, containsAll(['tasks', 'notes', 'meetings', 'ink_n1']));

    // The new account already has a newer version of the note.
    final newer = Note(id: 'n1', title: 'Yeni hesaptaki', body: 'x', createdAt: created, updatedAt: clock.add(const Duration(days: 1)));
    d.app.upsertNote(newer);
    await d.settle();
    d.bridge.pushed.clear();

    final added = await archives.restore(entry, d.app, d.meetings);
    await d.settle();
    expect(added['tasks'], 2);
    expect(added['notes'], 0);
    expect(added['meetings'], 1);
    expect(d.app.tasks.map((t) => t.id), contains('a1'));
    expect(d.app.notes.singleWhere((n) => n.id == 'n1').title, 'Yeni hesaptaki');
    expect(d.meetings.meetings.map((m) => m.id), contains('m1'));
    expect(keys(d.bridge.pushed), containsAll(['task:a1', 'meeting:m1']));
    expect(keys(d.bridge.pushed), isNot(contains('note:n1')));

    // Restoring twice adds nothing more.
    final again = await archives.restore(entry, d.app, d.meetings);
    expect(again.values.every((n) => n == 0), isTrue);

    await archives.delete(entry);
    expect(await archives.load(), isEmpty);
    expect(await d.store.read('archive_20261127120000_tasks'), isNull);
    expect(await d.store.read('archive_20261127120000_ink_n1'), isNull);
  });

  test('switched + upload true: reset sonrası bütün kayıtlar yeniden push edilir', () async {
    final d = await switchedDevice();
    d.bridge.pushed.clear();
    await d.sync.answerAccountPrompt(upload: true);
    expect(d.bridge.resets, 1);
    expect(d.sync.accountPrompt, isFalse);
    expect(d.sync.me, '_other');
    expect(keys(d.bridge.pushed), containsAll(['task:a1', 'task:a2', 'note:n1', 'meeting:m1', 'list:work']));
    expect(d.app.tasks.map((t) => t.id).toSet(), {'a1', 'a2'});
  });

  test('saklanan me ile yeni me farklıysa start da soru sorar', () async {
    final d = await boot();
    await d.sync.start();
    d.sync.dispose();
    d.bridge.statusValue = const BridgeStatus(account: CloudAccount.available, me: '_other');
    d.sync = d.newSync();
    d.bridge.pushed.clear();
    d.bridge.calls.clear();
    await d.sync.start();
    expect(d.sync.accountPrompt, isTrue);
    expect(d.bridge.pushed, isEmpty);
    expect(d.bridge.calls, isNot(contains('take')));
  });

  test('setEnabled(false): push ve take durur, veri kalır; deleteCloudData sonrası yeniden açınca her şey push edilir', () async {
    final d = await boot();
    d.addTask('a1');
    await d.sync.start();
    d.bridge.inbox.add(IncomingBatch(token: 't0', sent: d.sync.index.dirtyKeys.toList()));
    await d.sync.syncNow();

    await d.sync.setEnabled(false);
    expect(d.app.settings.iCloudSync, isFalse);
    expect(d.bridge.enabledCalls, [false]);
    expect(d.sync.status.state, SyncState.off);
    d.bridge.pushed.clear();
    final takes = d.bridge.takes;
    d.addTask('a2');
    d.bridge.inbox.add(const IncomingBatch(token: 't1', removedZones: ['list-work']));
    d.bridge.signal('inbox');
    await d.sync.syncNow();
    await d.sync.onResume();
    await d.settle();
    expect(d.bridge.pushed, isEmpty);
    expect(d.bridge.takes, takes);
    expect(d.app.tasks.map((t) => t.id).toSet(), {'a1', 'a2'});

    await d.sync.deleteCloudData();
    expect(d.bridge.deletes, 1);
    expect(d.app.settings.iCloudSync, isFalse);
    d.bridge.inbox.clear();
    await d.sync.setEnabled(true);
    expect(d.app.settings.iCloudSync, isTrue);
    expect(d.sync.status.state, SyncState.idle);
    expect(keys(d.bridge.pushed), containsAll(['task:a1', 'task:a2', 'list:work', 'list:personal']));
  });

  test('unsupported köprüde hiçbir çağrı yapılmaz', () async {
    final bridge = LoggingSyncBridge(isSupported: false);
    final d = await boot(bridge: bridge);
    d.addTask('a1');
    await d.sync.start();
    await d.sync.onResume();
    await d.sync.syncNow();
    await d.sync.setEnabled(false);
    await d.sync.setEnabled(true);
    await d.sync.deleteCloudData();
    await d.sync.answerAccountPrompt(upload: true);
    await d.settle();
    expect(bridge.calls, isEmpty);
    expect(bridge.starts, isEmpty);
    expect(d.sync.status.state, SyncState.unsupported);
  });

  test('varsayılan toplama süresi 2 sn', () async {
    final d = await boot();
    final sync = SyncController(
      app: d.app,
      meetings: d.meetings,
      bridge: d.bridge,
      index: RecordIndex(d.store, now: now),
      conflicts: ConflictLog(d.store),
    );
    expect(sync.debounce, const Duration(seconds: 2));
    sync.dispose();
  });

  test('uygulama yüklenmeden start hiçbir şey yapmaz', () async {
    final bridge = LoggingSyncBridge();
    final store = MemoryStore({'settings': Device.settingsDoc});
    final app = AppController(store: store, scheduler: NoopScheduler(), clock: now);
    final meetings = MeetingsController(store: store, now: now);
    final sync = SyncController(
      app: app,
      meetings: meetings,
      bridge: bridge,
      index: RecordIndex(store, now: now),
      conflicts: ConflictLog(store),
      clock: now,
    );
    await sync.start();
    await sync.syncNow();
    expect(bridge.calls, isEmpty);
    expect(sync.status.state, SyncState.off);
    sync.dispose();
    meetings.dispose();
    app.dispose();
  });

  test('toplantılar okunamadıysa anahtar açılınca da eşitleme başlamaz, toplantılar silinmez', () async {
    final d = await Device.boot(clock: now);
    d.meetings.applyRemote([Meeting(id: 'm1', title: 'T', startedAt: created, locale: 'tr_TR', updatedAt: created)], {});
    await d.meetings.flush();
    await d.sync.start();
    d.meetings.dispose();
    d.sync.dispose();
    final meetingKeys = d.bridge.pushed.where((r) => r.type == RecordType.meeting).map((r) => r.key).toSet();
    expect(meetingKeys, isNotEmpty);
    // Restart: the meetings document cannot be read.
    final store = _UnreadableMeetings(d.store.data);
    final app = AppController(store: store, scheduler: NoopScheduler(), clock: now, saveDelay: Duration.zero);
    await app.load();
    final meetings = MeetingsController(store: store, now: now);
    await expectLater(meetings.load(), throwsA(isA<StateError>()));
    final sync = SyncController(
      app: app,
      meetings: meetings,
      bridge: d.bridge,
      index: RecordIndex(store, now: now),
      conflicts: ConflictLog(store),
      clock: now,
      debounce: const Duration(milliseconds: 40),
    );
    d.bridge.calls.clear();
    final pushedBefore = d.bridge.pushed.length;
    await sync.setEnabled(false);
    await sync.setEnabled(true);
    await sync.onResume();
    await sync.syncNow();
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(d.bridge.calls.where((c) => c == 'push' || c == 'erase' || c == 'take'), isEmpty);
    expect(d.bridge.pushed.length, pushedBefore);
    sync.dispose();
    meetings.dispose();
    app.dispose();
  });

  test('30 günü geçen silme işaretleri start\'ta erase edilir', () async {
    final d = await boot();
    d.addTask('a1');
    await d.sync.start();
    d.app.deleteTask('a1');
    await d.settle();
    expect(d.bridge.pushed.where((r) => r.deleted).map((r) => r.key), ['task:a1']);
    d.sync.dispose();

    clock = clock.add(const Duration(days: 29));
    d.sync = d.newSync();
    await d.sync.start();
    expect(d.bridge.erased, isEmpty);
    d.sync.dispose();

    clock = clock.add(const Duration(days: 2));
    d.sync = d.newSync();
    await d.sync.start();
    expect(d.bridge.erased, [(type: RecordType.task, id: 'a1', zone: const ZoneRef.private('list-work'))]);
    expect(d.sync.index['task:a1'], isNull);
    // Once per launch: a second start erases nothing more.
    d.bridge.erased.clear();
    await d.sync.start();
    expect(d.bridge.erased, isEmpty);
  });
}

/// A store whose meetings document cannot be read.
class _UnreadableMeetings extends MemoryStore {
  _UnreadableMeetings(super.data);

  @override
  Future<String?> read(String key) {
    if (key == MeetingsController.storeKey) throw StateError('unreadable');
    return super.read(key);
  }
}
