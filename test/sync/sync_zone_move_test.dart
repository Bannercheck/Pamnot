import 'package:flutter_test/flutter_test.dart';
import 'package:pamnot/features/sync/sync_bridge.dart';
import 'package:pamnot/features/sync/sync_record.dart';
import 'package:pamnot/features/sync/zone_ref.dart';
import 'package:pamnot/models/task.dart';

import '../support/sync_harness.dart';
import '../support/sync_records.dart';
import '../support/sync_test_env.dart';

/// Final fix wave F6: records leaving a zone.
void main() {
  final env = SyncTestEnv()..install();

  group('F6: bölgeden çıkan kayıt', () {
    test('liste değiştiren görev: eski bölgeye silme işareti gider (kalıcı silme değil)', () async {
      final d = await env.boot();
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
      final d = await env.boot();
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
      final d = await env.boot();
      d.addTask('a1');
      await d.sync.start();
      d.bridge.inbox.add(IncomingBatch(token: 't0', sent: d.sync.index.dirtyKeys.toList()));
      await d.sync.syncNow();
      d.bridge.inbox.add(batchOf('t1', [taskIn('home', 'a1', deleted: true, at: env.clock)]));
      await d.sync.syncNow();
      expect(d.app.tasks.singleWhere((t) => t.id == 'a1').listId, 'work');
      expect(d.sync.index['task:a1']!.deleted, isFalse);
    });

    test('bu cihazın çıkardığı bölgeden yeniden gelen kayıt reddedilir: görev yerinde kalır, kopya çakışma günlüğüne, silme işareti yeniden gider',
        () async {
      final d = await env.boot();
      await d.sync.start();
      d.bridge.inbox.add(batchOf('t1', [sharedList('own1', 'L1'), sharedTask('own1', 'L1', 'st1')]));
      await d.sync.syncNow();
      final t = d.app.tasks.singleWhere((t) => t.id == 'st1');
      d.app.upsertTask(t.copyWith(listId: 'home'));
      await d.settle();
      d.bridge.inbox.add(IncomingBatch(token: 't2', sent: d.sync.index.dirtyKeys.toList()));
      await d.sync.syncNow();
      d.bridge.pushed.clear();

      env.clock = env.clock.add(const Duration(minutes: 5));
      final edited = SyncRecord(
        type: RecordType.task,
        id: 'st1',
        zone: const ZoneRef.shared('own1', 'list-L1'),
        updatedAt: env.clock,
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
      final d = await env.boot();
      d.addTask('a1');
      await d.sync.start();
      d.bridge.inbox.add(IncomingBatch(token: 't0', sent: d.sync.index.dirtyKeys.toList()));
      await d.sync.syncNow();
      env.clock = env.clock.add(const Duration(minutes: 1));
      d.bridge.inbox.add(batchOf('t1', [taskIn('home', 'a1', at: env.clock)]));
      await d.sync.syncNow();
      expect(d.app.tasks.singleWhere((t) => t.id == 'a1').listId, 'home');
      expect(d.sync.index['task:a1']!.zone, const ZoneRef.private('list-home'));
    });

    test('eski bölgedeki silme işareti 30 gün sonra kalıcı silinir', () async {
      final d = await env.boot();
      final t = d.addTask('a1');
      await d.sync.start();
      d.app.upsertTask(t.copyWith(listId: 'home'));
      await d.settle();
      d.sync.dispose();

      env.clock = env.clock.add(const Duration(days: 31));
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
