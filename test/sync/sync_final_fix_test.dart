import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:pamnot/data/store.dart';
import 'package:pamnot/features/sync/sync_bridge.dart';
import 'package:pamnot/features/sync/sync_controller.dart';
import 'package:pamnot/features/sync/sync_record.dart';
import 'package:pamnot/features/sync/zone_ref.dart';
import 'package:pamnot/models/task.dart';
import 'package:pamnot/models/task_list.dart';
import 'package:pamnot/state/app_controller.dart';

import '../support/sync_harness.dart';

/// Final fix wave: records that arrive before their list (F2), a private zone
/// deleted from another device (F3), sending after `signedIn` (F4), an
/// unreadable local document (F5) and records leaving a zone (F6).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => initializeDateFormatting());

  var clock = DateTime.utc(2026, 11, 27, 12);
  DateTime now() => clock;
  late Directory files;
  final devices = <Device>[];
  final savedPrint = debugPrint;
  final printed = <String>[];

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

  Future<Device> boot({LoggingSyncBridge? bridge, MemoryStore? store}) async {
    final d = await Device.boot(clock: now, bridge: bridge, store: store);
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
    payload: TaskItem(id: id, title: 'Ortak görev', createdAt: created, listId: 'shared:$owner:$listId').toJson(),
  );

  SyncRecord privateList(String id) => SyncRecord(
    type: RecordType.list,
    id: id,
    zone: ZoneRef.private('list-$id'),
    updatedAt: created,
    payload: TaskList(id: id, name: 'Özel', order: 9).toJson(),
  );

  SyncRecord taskIn(String listId, String id, {DateTime? at, String title = 'Uzak görev', bool deleted = false}) =>
      SyncRecord(
        type: RecordType.task,
        id: id,
        zone: ZoneRef.forList(listId),
        updatedAt: at ?? created,
        deleted: deleted,
        payload: deleted ? const {} : TaskItem(id: id, title: title, createdAt: created, listId: listId).toJson(),
      );

  group('F2: listesinden önce gelen görev', () {
    test('paylaşılan listenin görevi liste kaydından önce gelirse bekletilir; hiçbir yere taşınmaz ve push edilmez',
        () async {
      final d = await boot();
      await d.sync.start();
      d.bridge.pushed.clear();

      d.bridge.inbox.add(batchOf('t1', [sharedTask('own1', 'L1', 'st1')]));
      await d.sync.syncNow();
      await d.settle();
      expect(d.bridge.acked, contains('t1'));
      expect(d.app.tasks.where((t) => t.id == 'st1'), isEmpty);
      expect(d.bridge.pushed, isEmpty);
      expect(d.sync.index['task:st1'], isNull);

      d.bridge.inbox.add(batchOf('t2', [sharedList('own1', 'L1')]));
      await d.sync.syncNow();
      await d.settle();
      expect(d.app.tasks.singleWhere((t) => t.id == 'st1').listId, 'shared:own1:L1');
      expect(d.sync.index['task:st1']!.zone, const ZoneRef.shared('own1', 'list-L1'));
      expect(d.bridge.pushed, isEmpty);
    });

    test('özel listenin görevi liste kaydından önce gelirse (ikinci cihaz) Kişisel\'e düşmez, iCloud\'a geri gitmez',
        () async {
      final d = await boot();
      await d.sync.start();
      d.bridge.pushed.clear();

      d.bridge.inbox.add(batchOf('t1', [taskIn('P1', 'pt1')]));
      await d.sync.syncNow();
      await d.settle();
      expect(d.app.tasks.where((t) => t.id == 'pt1'), isEmpty);
      expect(d.bridge.pushed, isEmpty);

      d.bridge.inbox.add(batchOf('t2', [privateList('P1')]));
      await d.sync.syncNow();
      await d.settle();
      expect(d.app.tasks.singleWhere((t) => t.id == 'pt1').listId, 'P1');
      expect(d.sync.index['task:pt1']!.zone, const ZoneRef.private('list-P1'));
      expect(d.bridge.pushed, isEmpty);
    });

    test('bekleyen görev yeniden açılıştan sonra da liste gelince uygulanır', () async {
      final d = await boot();
      await d.sync.start();
      d.bridge.inbox.add(batchOf('t1', [taskIn('P1', 'pt1')]));
      await d.sync.syncNow();
      expect(d.app.tasks.where((t) => t.id == 'pt1'), isEmpty);

      d.sync.dispose();
      d.sync = d.newSync();
      await d.sync.start();
      d.bridge.pushed.clear();
      d.bridge.inbox.add(batchOf('t2', [privateList('P1')]));
      await d.sync.syncNow();
      await d.settle();
      expect(d.app.tasks.singleWhere((t) => t.id == 'pt1').listId, 'P1');
      expect(d.bridge.pushed, isEmpty);
    });

    test('paylaşılan bölge kalkınca o bölgenin bekleyen görevleri de bırakılır', () async {
      final d = await boot();
      await d.sync.start();
      d.bridge.inbox.add(batchOf('t1', [sharedTask('own1', 'L1', 'st1')]));
      await d.sync.syncNow();
      d.bridge.inbox.add(const IncomingBatch(token: 't2', removedZones: ['shared:own1:list-L1']));
      await d.sync.syncNow();
      d.bridge.inbox.add(batchOf('t3', [sharedList('own1', 'L1')]));
      await d.sync.syncNow();
      expect(d.app.tasks.where((t) => t.id == 'st1'), isEmpty);
    });
  });

  group('T28: ilk eşitlemede atama bildirimi seli', () {
    test('ilk indirmede onTasksApplied çağrılmaz; gelen kutusu bir kez boşaldıktan sonra çağrılır; yeniden açılışta da',
        () async {
      final d = await boot();
      final calls = <int>[];
      d.sync.onTasksApplied = (before, after) => calls.add(after.length);
      d.bridge.inbox.add(batchOf('t1', [taskIn('work', 'r1')]));
      d.bridge.inbox.add(batchOf('t2', [taskIn('work', 'r2')]));
      await d.sync.start();
      expect(d.app.tasks.map((t) => t.id), containsAll(['r1', 'r2']));
      expect(calls, isEmpty);

      d.bridge.inbox.add(batchOf('t3', [taskIn('work', 'r3')]));
      await d.sync.syncNow();
      expect(calls, hasLength(1));

      d.sync.dispose();
      d.sync = d.newSync()..onTasksApplied = (before, after) => calls.add(after.length);
      d.bridge.inbox.add(batchOf('t4', [taskIn('work', 'r4')]));
      await d.sync.start();
      expect(calls, hasLength(2));
    });
  });

  group('F3: özel bölge başka cihazdan silindi', () {
    test('yerel liste ve görevler kalır; bölgenin dizin kayıtları unutulur; bu cihazda eşitleme kapanır', () async {
      final d = await boot();
      d.addTask('clean');
      d.addTask('dirty');
      d.addTask('other', listId: 'home');
      await d.sync.start();
      d.bridge.inbox.add(const IncomingBatch(token: 't0', sent: ['task:clean', 'list:work']));
      await d.sync.syncNow();
      d.bridge.pushed.clear();
      expect(d.sync.cloudDataRemoved, isFalse);

      d.bridge.inbox.add(const IncomingBatch(token: 't1', removedZones: ['list-work', 'personal']));
      await d.sync.syncNow();
      await d.settle();
      expect(d.bridge.acked, contains('t1'));
      expect(d.app.lists.map((l) => l.id), contains('work'));
      expect(d.app.tasks.map((t) => t.id).toSet(), {'clean', 'dirty', 'other'});
      expect(d.app.tasks.firstWhere((t) => t.id == 'clean').listId, 'work');
      expect(d.sync.index['task:clean'], isNull);
      expect(d.sync.index['list:work'], isNull);
      expect(d.sync.index['task:other'], isNotNull);
      expect(d.app.settings.iCloudSync, isFalse);
      expect(d.sync.status.state, SyncState.off);
      expect(d.sync.cloudDataRemoved, isTrue);
      expect(d.bridge.enabledCalls, contains(false));
      expect(d.bridge.pushed, isEmpty);

      // Survives a restart until the user turns sync back on.
      d.sync.dispose();
      d.sync = d.newSync();
      await d.sync.start();
      expect(d.sync.cloudDataRemoved, isTrue);

      await d.sync.setEnabled(true);
      await d.settle();
      expect(d.sync.cloudDataRemoved, isFalse);
      expect(keys(d.bridge.pushed), containsAll(['task:clean', 'task:dirty', 'list:work']));
    });
  });

  group('F4: signedIn', () {
    test('signedIn kabul edilince motor yeniden başlatılır (gönderme duraklaması kalkar)', () async {
      final d = await boot();
      await d.sync.start();
      expect(d.bridge.starts, [true]);
      d.bridge.inbox.add(const IncomingBatch(token: 't1', account: 'signedIn'));
      await d.sync.syncNow();
      expect(d.bridge.starts, [true, true]);
      expect(d.bridge.acked, contains('t1'));
      expect(d.sync.accountPrompt, isFalse);
    });

    test('signedIn başka bir kullanıcıyla gelirse motor başlatılmaz; soru sorulur', () async {
      final d = await boot();
      await d.sync.start();
      d.bridge.statusValue = const BridgeStatus(account: CloudAccount.available, me: '_other');
      d.bridge.inbox.add(const IncomingBatch(token: 't1', account: 'signedIn'));
      await d.sync.syncNow();
      expect(d.bridge.starts, [true]);
      expect(d.sync.accountPrompt, isTrue);
    });
  });

  group('F5: okunamayan yerel belge', () {
    test('bozuk tasks belgesi iCloud\'a silme işareti göndermez; ham belge saklanır; günlük içerik basmaz', () async {
      final d = await boot();
      d.addTask('a1', title: 'Gizli başlık');
      d.addTask('a2');
      await d.sync.start();
      d.bridge.inbox.add(IncomingBatch(token: 't0', sent: d.sync.index.dirtyKeys.toList()));
      await d.sync.syncNow();
      await d.app.flush();
      d.sync.dispose();
      d.meetings.dispose();
      d.app.dispose();
      devices.remove(d);

      const broken = '{"items": [{"id": "a1", "title": "Gizli başlık"';
      d.store.data['tasks'] = broken;
      printed.clear();
      final bridge = d.bridge..pushed.clear();
      final e = await boot(bridge: bridge, store: d.store);
      expect(e.app.unreadableSlices, {Slice.tasks});
      expect(printed.where((p) => p.contains('Gizli')), isEmpty);
      expect(printed.any((p) => p.contains('tasks')), isTrue);
      final backups = [for (final k in e.store.data.keys) if (k.startsWith('unreadable_tasks_')) k];
      expect(backups, hasLength(1));
      expect(e.store.data[backups.single], broken);

      await e.sync.start();
      e.addTask('b1');
      await e.settle();
      expect(e.bridge.pushed.where((r) => r.deleted), isEmpty);
      expect(e.sync.index['task:a1'], isNull);

      // The next launch reads the rewritten document: still no tombstones.
      await e.app.flush();
      e.sync.dispose();
      e.meetings.dispose();
      e.app.dispose();
      devices.remove(e);
      bridge.pushed.clear();
      final f = await boot(bridge: bridge, store: d.store);
      await f.sync.start();
      await f.settle();
      expect(f.app.unreadableSlices, isEmpty);
      expect(f.bridge.pushed.where((r) => r.deleted), isEmpty);
    });
  });

  group('F6: bölgeden çıkan kayıt', () {
    test('liste değiştiren görev: eski bölgeye silme işareti gider (kalıcı silme değil)', () async {
      final d = await boot();
      final t = d.addTask('a1');
      await d.sync.start();
      d.bridge.pushed.clear();
      d.app.upsertTask(t.copyWith(listId: 'home'));
      await d.settle();
      final live = d.bridge.pushed.where((r) => !r.deleted).toList();
      final gone = d.bridge.pushed.where((r) => r.deleted).toList();
      expect(live.single.zone, const ZoneRef.private('list-home'));
      expect(gone.single.key, 'task:a1');
      expect(gone.single.zone, const ZoneRef.private('list-work'));
      expect(d.bridge.erased, isEmpty);
    });

    test('ortak listeden çıkarılan görev: ortak bölgeye silme işareti gider', () async {
      final d = await boot();
      await d.sync.start();
      d.bridge.inbox.add(batchOf('t1', [sharedList('own1', 'L1'), sharedTask('own1', 'L1', 'st1')]));
      await d.sync.syncNow();
      d.bridge.pushed.clear();
      final t = d.app.tasks.singleWhere((t) => t.id == 'st1');
      d.app.upsertTask(t.copyWith(listId: 'home'));
      await d.settle();
      final gone = d.bridge.pushed.where((r) => r.deleted).single;
      expect(gone.zone, const ZoneRef.shared('own1', 'list-L1'));
      expect(d.bridge.pushed.where((r) => !r.deleted).single.zone, const ZoneRef.private('list-home'));
    });

    test('yerel dizindekinden başka bölgeden gelen silme işareti uygulanmaz', () async {
      final d = await boot();
      d.addTask('a1');
      await d.sync.start();
      d.bridge.inbox.add(IncomingBatch(token: 't0', sent: d.sync.index.dirtyKeys.toList()));
      await d.sync.syncNow();
      d.bridge.inbox.add(batchOf('t1', [taskIn('home', 'a1', deleted: true, at: clock)]));
      await d.sync.syncNow();
      expect(d.app.tasks.singleWhere((t) => t.id == 'a1').listId, 'work');
      expect(d.sync.index['task:a1']!.deleted, isFalse);
    });

    test('bu cihazın çıkardığı bölgeden yeniden gelen kayıt reddedilir: görev yerinde kalır, kopya çakışma günlüğüne, silme işareti yeniden gider',
        () async {
      final d = await boot();
      await d.sync.start();
      d.bridge.inbox.add(batchOf('t1', [sharedList('own1', 'L1'), sharedTask('own1', 'L1', 'st1')]));
      await d.sync.syncNow();
      final t = d.app.tasks.singleWhere((t) => t.id == 'st1');
      d.app.upsertTask(t.copyWith(listId: 'home'));
      await d.settle();
      d.bridge.inbox.add(IncomingBatch(token: 't2', sent: d.sync.index.dirtyKeys.toList()));
      await d.sync.syncNow();
      d.bridge.pushed.clear();

      clock = clock.add(const Duration(minutes: 5));
      final edited = SyncRecord(
        type: RecordType.task,
        id: 'st1',
        zone: const ZoneRef.shared('own1', 'list-L1'),
        updatedAt: clock,
        payload: TaskItem(id: 'st1', title: 'Bob düzenledi', createdAt: created, listId: 'shared:own1:L1').toJson(),
      );
      d.bridge.inbox.add(batchOf('t3', [edited]));
      await d.sync.syncNow();
      await d.settle();
      final here = d.app.tasks.singleWhere((t) => t.id == 'st1');
      expect(here.listId, 'home');
      expect(here.title, isNot('Bob düzenledi'));
      expect(d.sync.index['task:st1']!.zone, const ZoneRef.private('list-home'));
      expect(d.sync.conflicts.copies.map((c) => c.key), contains('task:st1'));
      final again = d.bridge.pushed.where((r) => r.deleted && r.key == 'task:st1').toList();
      expect(again.single.zone, const ZoneRef.shared('own1', 'list-L1'));
    });

    test('başka cihazın taşıdığı kayıt (bu cihaz o bölgeden çıkarmadı) uygulanır', () async {
      final d = await boot();
      d.addTask('a1');
      await d.sync.start();
      d.bridge.inbox.add(IncomingBatch(token: 't0', sent: d.sync.index.dirtyKeys.toList()));
      await d.sync.syncNow();
      clock = clock.add(const Duration(minutes: 1));
      d.bridge.inbox.add(batchOf('t1', [taskIn('home', 'a1', at: clock)]));
      await d.sync.syncNow();
      expect(d.app.tasks.singleWhere((t) => t.id == 'a1').listId, 'home');
      expect(d.sync.index['task:a1']!.zone, const ZoneRef.private('list-home'));
    });

    test('eski bölgedeki silme işareti 30 gün sonra kalıcı silinir', () async {
      final d = await boot();
      final t = d.addTask('a1');
      await d.sync.start();
      d.app.upsertTask(t.copyWith(listId: 'home'));
      await d.settle();
      d.sync.dispose();

      clock = clock.add(const Duration(days: 31));
      d.sync = d.newSync();
      await d.sync.start();
      expect(d.bridge.erased, [(type: RecordType.task, id: 'a1', zone: const ZoneRef.private('list-work'))]);
      d.bridge.erased.clear();
      d.sync.dispose();
      d.sync = d.newSync();
      await d.sync.start();
      expect(d.bridge.erased, isEmpty);
    });
  });
}
