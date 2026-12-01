import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:pamnot/features/meetings/meeting.dart';
import 'package:pamnot/features/sync/record_index.dart';
import 'package:pamnot/features/sync/sync_bridge.dart';
import 'package:pamnot/features/sync/sync_controller.dart';
import 'package:pamnot/features/sync/sync_files.dart';
import 'package:pamnot/features/sync/sync_inbound.dart';
import 'package:pamnot/features/sync/sync_record.dart';
import 'package:pamnot/features/sync/zone_ref.dart';
import 'package:pamnot/models/ink.dart';
import 'package:pamnot/models/note.dart';
import 'package:pamnot/models/task.dart';

import '../support/sync_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => initializeDateFormatting());

  var clock = DateTime.utc(2026, 11, 27, 12);
  DateTime now() => clock;
  late Directory files;
  final devices = <Device>[];
  final printed = <String>[];
  final savedPrint = debugPrint;

  setUp(() {
    clock = DateTime.utc(2026, 11, 27, 12);
    files = Directory.systemTemp.createTempSync('pamnot_sync');
    Directory('${files.path}/tmp').createSync();
    Directory('${files.path}/cache').createSync();
    mockPathProvider(files);
    printed.clear();
    debugPrint = (String? m, {int? wrapWidth}) => printed.add(m ?? '');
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

  Future<Device> boot({Duration debounce = const Duration(milliseconds: 40)}) async {
    final d = await Device.boot(clock: now, debounce: debounce);
    devices.add(d);
    return d;
  }

  Set<String> keys(Iterable<SyncRecord> rs) => {for (final r in rs) r.key};

  SyncRecord taskRecord(TaskItem t, DateTime at, {ZoneRef? zone}) => SyncRecord(
    type: RecordType.task,
    id: t.id,
    zone: zone ?? ZoneRef.forList(t.listId),
    updatedAt: at,
    payload: t.toJson(),
  );

  InkStroke stroke(double x) => InkStroke(data: Float32List.fromList([x, 2, 0.5, 0, x + 1, 4, 0.5, 10]), color: 0xff000000, width: 2);

  test('ilk start: göç sonrası bütün kayıtlar push edilir; ikinci start hiçbir şey push etmez', () async {
    final d = await boot();
    d.addTask('a1');
    d.app.upsertNote(Note(id: 'n1', title: 'Not', body: 'b', createdAt: created, updatedAt: created));
    await d.meetings.flush();
    await d.sync.start();
    expect(d.sync.status.state, SyncState.idle);
    expect(d.sync.me, '_me');
    expect(keys(d.bridge.pushed), {
      'list:personal',
      'list:work',
      'list:school',
      'list:shopping',
      'list:home',
      'task:a1',
      'note:n1',
    });
    final pristine = d.bridge.pushed.firstWhere((r) => r.key == 'list:work');
    expect(pristine.updatedAt, RecordIndex.pristineTime);

    d.sync.dispose();
    d.sync = d.newSync();
    d.bridge.pushed.clear();
    await d.sync.start();
    expect(d.bridge.pushed, isEmpty);
    expect(d.sync.status.state, SyncState.idle);
  });

  test('2 sn içinde 5 değişiklik tek push; yalnız değişen kayıtlar gider', () async {
    final d = await boot(debounce: const Duration(milliseconds: 80));
    d.addTask('a1');
    d.addTask('b1');
    await d.sync.start();
    d.bridge.pushed.clear();
    d.bridge.calls.clear();
    for (var i = 0; i < 4; i++) {
      d.app.upsertTask(d.app.tasks.firstWhere((t) => t.id == 'a1').copyWith(title: 'değişti $i'));
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    d.addTask('a2');
    await d.settle(const Duration(milliseconds: 250));
    expect(d.bridge.pushCalls, 1);
    expect(keys(d.bridge.pushed), {'task:a1', 'task:a2'});
    expect(d.bridge.pushed.firstWhere((r) => r.key == 'task:a1').payload['title'], 'değişti 3');
  });

  // Final fix (F6): the old zone gets a tombstone, not an erase, so the
  // people a list is shared with lose the copy too.
  test('RF3: liste değiştiren görev yeni bölgeye push, eski bölgeye silme işareti', () async {
    final d = await boot();
    final t = d.addTask('a1');
    await d.sync.start();
    d.bridge.pushed.clear();
    d.app.upsertTask(t.copyWith(listId: 'home'));
    await d.settle();
    expect(keys(d.bridge.pushed), {'task:a1'});
    expect(d.bridge.pushed.first.zone, const ZoneRef.private('list-home'));
    expect(d.bridge.pushed.first.deleted, isFalse);
    expect(d.bridge.pushed.last.zone, const ZoneRef.private('list-work'));
    expect(d.bridge.pushed.last.deleted, isTrue);
    expect(d.bridge.erased, isEmpty);
  });

  test('RF3: yalnız mürekkebi değişen not assetPath ile push edilir', () async {
    final d = await boot();
    final n = Note(id: 'n1', title: 'Not', body: 'b', ink: [stroke(1)], createdAt: created, updatedAt: created);
    d.app.upsertNote(n, inkChanged: true);
    await d.sync.start();
    final first = d.bridge.pushed.firstWhere((r) => r.key == 'note:n1');
    expect(first.assetPath, isNotNull);
    d.bridge.pushed.clear();

    d.app.upsertNote(n.copyWith(ink: [stroke(7), stroke(8)], updatedAt: created.add(const Duration(minutes: 1))),
        inkChanged: true);
    await d.settle();
    final sent = d.bridge.pushed.single;
    expect(sent.key, 'note:n1');
    expect(sent.assetPath, isNotNull);
    final ink = InkCodec.decode((await readAsset(sent.assetPath!))!);
    expect(ink, hasLength(2));
    expect(ink.first.data.first, 7);
  });

  test('gelen mürekkepli not: mürekkep okunur ve inkChanged ile uygulanır; bozuk mürekkep dosyasında yerel mürekkep korunur',
      () async {
    final d = await boot();
    await d.sync.start();
    final asset = File('${files.path}/cache/n1.asset')..writeAsStringSync(InkCodec.encode([stroke(3)]));
    final remote = Note(id: 'n1', title: 'Uzak', body: 'b', ink: [stroke(3)], createdAt: created, updatedAt: created);
    d.bridge.inbox.add(IncomingBatch(token: 't1', records: [
      {...SyncRecord(type: RecordType.note, id: 'n1', zone: ZoneRef.personal, updatedAt: created, payload: remote.toJson())
          .toWire(), 'asset': asset.path},
    ]));
    await d.sync.syncNow();
    final got = d.app.notes.single;
    expect(got.title, 'Uzak');
    expect(got.ink, hasLength(1));
    expect(got.ink.single.data.first, 3);

    // A damaged ink file: the text still arrives, the ink here stays.
    asset.writeAsStringSync('bozuk');
    final later = remote.copyWith(title: 'Yeni başlık', updatedAt: created.add(const Duration(hours: 1)));
    d.bridge.inbox.add(IncomingBatch(token: 't2', records: [
      {...SyncRecord(type: RecordType.note, id: 'n1', zone: ZoneRef.personal, updatedAt: later.updatedAt, payload: later.toJson())
          .toWire(), 'asset': asset.path},
    ]));
    await d.sync.syncNow();
    expect(d.app.notes.single.title, 'Yeni başlık');
    expect(d.app.notes.single.ink.single.data.first, 3);
    expect(d.bridge.acked, ['t1', 't2']);
  });

  test('gelen toplu iş tek applyRemote ile uygulanır (dinleyici bir kez); adopt sonrası geri push yok; en son ack', () async {
    final d = await boot();
    await d.sync.start();
    d.bridge.inbox.add(batchOf('t1', [
      taskRecord(TaskItem(id: 'r1', title: 'Uzak 1', createdAt: created, listId: 'work'), created),
      taskRecord(TaskItem(id: 'r2', title: 'Uzak 2', createdAt: created, listId: 'home'), created),
      SyncRecord(
        type: RecordType.meeting,
        id: 'm1',
        zone: ZoneRef.personal,
        updatedAt: created,
        payload: Meeting(id: 'm1', title: 'Toplantı', startedAt: created, locale: 'tr_TR', updatedAt: created).toJson(),
      ),
    ]));
    var meetingNotes = 0;
    d.meetings.addListener(() => meetingNotes++);
    final before = d.appNotifications;
    d.bridge.calls.clear();
    d.bridge.pushed.clear();
    await d.sync.syncNow();
    expect(d.appNotifications - before, 1);
    expect(meetingNotes, 1);
    expect(d.app.tasks.map((t) => t.id), containsAll(['r1', 'r2']));
    expect(d.meetings.meetings.single.id, 'm1');
    final effects = d.bridge.calls.where((c) => const {'push', 'erase', 'ack'}.contains(c)).toList();
    expect(effects.last, 'ack');
    await d.settle();
    expect(d.bridge.pushed, isEmpty);
    expect(d.sync.index['task:r1']!.dirty, isFalse);
  });

  test('yalnız gelen toplu iş: dizin ack öncesi kaydedilir; yeniden açılışta geri push yok', () async {
    final d = await boot();
    await d.sync.start();
    d.bridge.inbox.add(batchOf('t1', [
      taskRecord(TaskItem(id: 'r1', title: 'Uzak 1', createdAt: created, listId: 'work'), created),
    ]));
    d.bridge.pushed.clear();
    await d.sync.syncNow();
    expect(d.bridge.acked, ['t1']);
    expect(d.bridge.pushed, isEmpty);
    await d.settle();

    clock = clock.add(const Duration(days: 8));
    d.sync.dispose();
    d.sync = d.newSync();
    await d.sync.start();
    await d.settle();
    expect(d.bridge.pushed, isEmpty);
    expect(d.sync.index['task:r1']!.dirty, isFalse);
    expect(d.sync.index['task:r1']!.updatedAt, created);
  });

  test('inbox sinyali toplu işi alır', () async {
    final d = await boot();
    await d.sync.start();
    d.bridge.inbox.add(batchOf('t1', [taskRecord(TaskItem(id: 'r1', title: 'x', createdAt: created, listId: 'work'), created)]));
    d.bridge.signal('inbox');
    await d.settle();
    expect(d.app.tasks.single.id, 'r1');
    expect(d.bridge.acked, ['t1']);
  });

  test('ack öncesi çökme: aynı toplu iş ikinci kez uygulanınca veri aynı kalır, kopya oluşmaz', () async {
    final d = await boot();
    await d.sync.start();
    d.bridge.inbox.add(batchOf('t1', [
      taskRecord(TaskItem(id: 'r1', title: 'Uzak', createdAt: created, listId: 'work'), created),
      taskRecord(TaskItem(id: 'r2', title: 'Uzak 2', createdAt: created, listId: 'work'), created),
    ]));
    d.bridge.failNextAck = true;
    await d.sync.syncNow();
    expect(d.bridge.acked, isEmpty);
    expect(d.sync.status.state, SyncState.error);
    final first = [for (final t in d.app.tasks) t.toJson()];

    await d.sync.syncNow();
    expect(d.bridge.acked, ['t1']);
    expect([for (final t in d.app.tasks) t.toJson()], first);
    expect(d.app.tasks, hasLength(2));
    expect(d.sync.conflicts.copies, isEmpty);
    expect(d.sync.status.state, SyncState.idle);
  });

  test('RF3: yerelde kirli görev + uzak sürüm → birleşir, kaybeden ConflictLog\'da, birleşmiş sürüm yeniden push', () async {
    final d = await boot();
    await d.sync.start();
    clock = DateTime.utc(2026, 11, 27, 13);
    d.app.upsertTask(TaskItem(
      id: 'a1',
      title: 'Yerel',
      createdAt: created,
      listId: 'work',
      subtasks: const [SubTask(id: 's1', title: 'Bir', done: true)],
    ));
    await d.settle();
    d.bridge.pushed.clear();

    final remoteAt = DateTime.utc(2026, 11, 27, 14);
    clock = DateTime.utc(2026, 11, 27, 15);
    d.bridge.inbox.add(batchOf('t1', [
      taskRecord(
        TaskItem(
          id: 'a1',
          title: 'Uzak',
          createdAt: created,
          listId: 'work',
          subtasks: const [SubTask(id: 's1', title: 'Bir'), SubTask(id: 's2', title: 'İki')],
        ),
        remoteAt,
      ),
    ]));
    await d.sync.syncNow();
    final t = d.app.tasks.single;
    expect(t.title, 'Uzak');
    expect([for (final s in t.subtasks) (s.id, s.done)], [('s1', true), ('s2', false)]);
    expect(d.sync.conflicts.copies.single.key, 'task:a1');
    expect(d.sync.conflicts.copies.single.payload['title'], 'Yerel');
    final again = d.bridge.pushed.where((r) => r.key == 'task:a1').toList();
    expect(again, hasLength(1));
    expect(again.single.updatedAt, remoteAt.add(const Duration(milliseconds: 1)));
    expect((again.single.payload['subtasks']! as List).length, 2);
    expect(again.single.payload['list'], 'work');
  });

  test('yerel sürüm daha yeniyse uygulanmaz ve yeniden push edilir', () async {
    final d = await boot();
    await d.sync.start();
    clock = DateTime.utc(2026, 11, 27, 15);
    d.addTask('a1', title: 'Yerel yeni');
    await d.settle();
    d.bridge.pushed.clear();
    d.bridge.inbox.add(batchOf('t1', [
      taskRecord(TaskItem(id: 'a1', title: 'Uzak eski', createdAt: created, listId: 'work'), DateTime.utc(2026, 11, 27, 14)),
    ]));
    await d.sync.syncNow();
    expect(d.app.tasks.single.title, 'Yerel yeni');
    expect(d.bridge.pushed.single.payload['title'], 'Yerel yeni');
    expect(d.sync.conflicts.copies, isEmpty);
  });

  test('gönderilmemiş yerel değişiklik gelen toplu işten önce taranır, ezilmez', () async {
    final d = await boot(debounce: const Duration(seconds: 30));
    final t = d.addTask('a1');
    await d.sync.start();
    d.bridge.inbox.add(IncomingBatch(token: 't0', sent: d.sync.index.dirtyKeys.toList()));
    await d.sync.syncNow();
    expect(d.sync.index['task:a1']!.dirty, isFalse);
    clock = DateTime.utc(2026, 11, 27, 15);
    d.app.upsertTask(t.copyWith(title: 'Yerel yeni'));
    // The debounce has not fired; the incoming older version must not win.
    d.bridge.inbox.add(batchOf('t1', [
      taskRecord(TaskItem(id: 'a1', title: 'Uzak eski', createdAt: created, listId: 'work'), DateTime.utc(2026, 11, 27, 14)),
    ]));
    await d.sync.syncNow();
    expect(d.app.tasks.single.title, 'Yerel yeni');
  });

  test('RF1: iki cihazın hazır listeleri birleşir; iki cihazın farklı görevlerinin hepsi kalır', () async {
    final a = await boot();
    final b = await boot();
    a.addTask('a1');
    b.addTask('b1', listId: 'home');
    await a.sync.start();
    await b.sync.start();
    a.bridge.inbox.add(batchOf('from-b', b.bridge.pushed));
    b.bridge.inbox.add(batchOf('from-a', a.bridge.pushed));
    await a.sync.syncNow();
    await b.sync.syncNow();
    for (final d in [a, b]) {
      expect(d.app.lists.map((l) => l.id).toSet(), {'personal', 'work', 'school', 'shopping', 'home'});
      expect(d.app.tasks.map((t) => t.id).toSet(), {'a1', 'b1'});
      expect(d.sync.conflicts.copies, isEmpty);
    }
    expect(a.app.tasks.firstWhere((t) => t.id == 'b1').listId, 'home');
  });

  test('RF2: reddedilen kayıt uygulanmaz, diğerleri uygulanır, toplu iş ack edilir', () async {
    final d = await boot();
    await d.sync.start();
    final secret = 'gizli${'x' * 600}';
    d.bridge.inbox.add(batchOf('t1', [
      taskRecord(TaskItem(id: 'bad', title: secret, createdAt: created, listId: 'work'), created),
      taskRecord(TaskItem(id: 'ok', title: 'İyi', createdAt: created, listId: 'work'), created),
    ]));
    await d.sync.syncNow();
    expect(d.app.tasks.map((t) => t.id), ['ok']);
    expect(d.bridge.acked, ['t1']);
    expect(printed.where((l) => l.contains('task:bad') && l.contains('limit')), hasLength(1));
    expect(printed.where((l) => l.contains('gizli')), isEmpty);
  });

  test('100 000 karakterlik toplu iş Isolate.run yolundan geçer ve aynı sonucu verir', () async {
    final d = await boot();
    await d.sync.start();
    final records = [
      for (var i = 0; i < 20; i++)
        taskRecord(TaskItem(id: 'big$i', title: 'Büyük $i', notes: 'n' * 5000, createdAt: created, listId: 'work'), created),
    ];
    final wires = [for (final r in records) r.toWire()];
    expect(needsIsolate(wires), isTrue);
    expect(needsIsolate(wires.take(5).toList()), isFalse);
    final viaIsolate = await decodeIncoming(wires, clock);
    expect(viaIsolate.records.map((r) => r.key), records.map((r) => r.key));
    expect(viaIsolate.records.first.payload, records.first.payload);

    d.bridge.inbox.add(batchOf('t1', records));
    await d.sync.syncNow();
    expect(d.app.tasks, hasLength(20));
    expect(d.app.tasks.first.notes, 'n' * 5000);
  });

  test('failed quota → storageFull; network → kayıt kirli kalır ve sonraki syncNow\'da yeniden gider', () async {
    final d = await boot();
    d.addTask('a1');
    d.addTask('a2');
    await d.sync.start();
    d.bridge.inbox.add(const IncomingBatch(token: 't1', failed: [(key: 'task:a1', code: 'quota')]));
    await d.sync.syncNow();
    expect(d.sync.status.state, SyncState.storageFull);

    d.bridge.inbox.add(const IncomingBatch(token: 't2', sent: ['task:a1'], failed: [(key: 'task:a2', code: 'network')]));
    d.bridge.pushed.clear();
    await d.sync.syncNow();
    expect(d.sync.index['task:a2']!.dirty, isTrue);
    expect(d.sync.index['task:a1']!.dirty, isFalse);
    expect(d.sync.status.state, SyncState.idle);
    // This round retried the quota failure; the network failure waits for
    // the next round, so a failing record is not sent again at once.
    expect(keys(d.bridge.pushed), {'task:a1'});
    d.bridge.pushed.clear();
    await d.sync.syncNow();
    expect(keys(d.bridge.pushed), {'task:a2'});
  });
}
