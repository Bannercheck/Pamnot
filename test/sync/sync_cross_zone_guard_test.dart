import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pamnot/features/sync/sync_bridge.dart';
import 'package:pamnot/features/sync/zone_ref.dart';
import 'package:pamnot/models/task.dart';

import '../support/sync_harness.dart';
import '../support/sync_records.dart';
import '../support/sync_test_env.dart';

/// Fifth final fix wave F1: a live record written into a shared zone with
/// the id of a task in another zone here. Others in a shared zone are not
/// trusted: a task of this user's unshared list is never taken from one; a
/// move across a shared zone is applied only once the tombstone in the zone
/// it left is seen.
void main() {
  final env = SyncTestEnv()..install();

  /// A device with task a1 in its unshared list 'work', in iCloud, and the
  /// shared list L1 of own1.
  Future<Device> synced() async {
    final d = await env.boot();
    d.addTask('a1', title: 'Yerel');
    await d.sync.start();
    d.bridge.inbox.add(
      IncomingBatch(token: 't0', sent: d.sync.index.dirtyKeys.toList(), records: [sharedList('own1', 'L1').toWire()]),
    );
    await d.sync.syncNow();
    d.bridge.pushed.clear();
    return d;
  }

  void expectLocalKept(Device d, {String title = 'Yerel'}) {
    final t = d.app.tasks.singleWhere((t) => t.id == 'a1');
    expect(t.listId, 'work');
    expect(t.title, title);
    expect(d.sync.index['task:a1']!.zone, const ZoneRef.private('list-work'));
    expect(d.bridge.pushed.where((r) => r.zone != const ZoneRef.private('list-work')), isEmpty);
  }

  /// The clean version here went to the conflict log when it was taken.
  void expectLoggedLocal(Device d) {
    final copy = d.sync.conflicts.copies.singleWhere((c) => c.key == 'task:a1');
    expect(TaskItem.fromJson(copy.payload.cast<String, Object?>()).title, 'Yerel');
  }

  group('F1: paylaşılan bölgeden gelen kayıt, paylaşılmayan özel listedeki görevi almaz', () {
    test('temiz yerel görev: bekler, yerel kalır, hiçbir şey gönderilmez; 30 gün sonra çakışma günlüğüne', () async {
      final d = await synced();
      env.clock = env.clock.add(const Duration(minutes: 1));
      d.bridge.inbox.add(batchOf('t1', [sharedTask('own1', 'L1', 'a1', at: env.clock, title: 'Saldırgan')]));
      await d.sync.syncNow();
      await d.settle();
      expectLocalKept(d);
      expect(d.bridge.pushed, isEmpty);
      expect(d.sync.conflicts.copies, isEmpty);

      env.clock = env.clock.add(const Duration(days: 31));
      d.bridge.inbox.add(batchOf('t2', [sharedList('own1', 'L1')]));
      await d.sync.syncNow();
      await d.settle();
      expectLocalKept(d);
      expect(d.bridge.pushed, isEmpty);
      final copy = d.sync.conflicts.copies.singleWhere((c) => c.key == 'task:a1');
      expect(TaskItem.fromJson(copy.payload.cast<String, Object?>()).title, 'Saldırgan');
    });

    test('kirli yerel görev: birleştirilmez, alt görev ve tamamlanma paylaşılan bölgeye gitmez', () async {
      final d = await synced();
      env.clock = env.clock.add(const Duration(minutes: 1));
      final local = d.app.tasks.singleWhere((t) => t.id == 'a1');
      d.app.upsertTask(
        local.copyWith(
          done: true,
          subtasks: const [SubTask(id: 's1', title: 'Gizli')],
        ),
      );
      env.clock = env.clock.add(const Duration(minutes: 1));
      d.bridge.inbox.add(batchOf('t1', [sharedTask('own1', 'L1', 'a1', at: env.clock, title: 'Saldırgan')]));
      await d.sync.syncNow();
      await d.settle();
      expectLocalKept(d);
      final t = d.app.tasks.singleWhere((t) => t.id == 'a1');
      expect(t.done, isTrue);
      expect(t.subtasks.single.title, 'Gizli');
      expect(d.bridge.pushed.where((r) => r.zone.isShared), isEmpty);
      expect(d.sync.conflicts.copies, isEmpty);
    });

    test('bu kullanıcının paylaştığı listesinden gelen kayıt da bekler', () async {
      final d = await synced();
      d.sync.isListShared = (id) => id == 'home';
      env.clock = env.clock.add(const Duration(minutes: 1));
      d.bridge.inbox.add(batchOf('t1', [taskIn('home', 'a1', at: env.clock, title: 'Katılımcı')]));
      await d.sync.syncNow();
      await d.settle();
      expectLocalKept(d);
      expect(d.bridge.pushed, isEmpty);
      expect(d.sync.conflicts.copies, isEmpty);
    });

    test('iki paylaşılmayan özel liste arasındaki taşıma eskisi gibi hemen uygulanır', () async {
      final d = await synced();
      env.clock = env.clock.add(const Duration(minutes: 1));
      d.bridge.inbox.add(batchOf('t1', [taskIn('home', 'a1', at: env.clock, title: 'Taşındı')]));
      await d.sync.syncNow();
      await d.settle();
      expect(d.app.tasks.singleWhere((t) => t.id == 'a1').listId, 'home');
    });
  });

  group('F1: bu hesabın ikinci cihazında yapılan meşru taşıma', () {
    for (final movedFirst in [true, false]) {
      final order = movedFirst ? '[paylaşılan bölge, silme işareti]' : '[silme işareti, paylaşılan bölge]';
      test('özel → paylaşılan, aynı toplu işte $order: taşınır', () async {
        final d = await synced();
        env.clock = env.clock.add(const Duration(minutes: 1));
        final moved = sharedTask('own1', 'L1', 'a1', at: env.clock, title: 'Taşındı');
        final tomb = taskIn('work', 'a1', at: env.clock, deleted: true);
        d.bridge.inbox.add(batchOf('t1', movedFirst ? [moved, tomb] : [tomb, moved]));
        await d.sync.syncNow();
        await d.settle();
        final t = d.app.tasks.singleWhere((t) => t.id == 'a1');
        expect(t.listId, 'shared:own1:L1');
        expect(t.title, 'Taşındı');
        expect(d.sync.index['task:a1']!.zone, const ZoneRef.shared('own1', 'list-L1'));
        // Seventh final fix wave F1: taken, the version here is in the log.
        expectLoggedLocal(d);
        expect(d.bridge.pushed, isEmpty);
      });
    }

    test('özel → paylaşılan, silme işareti önceki toplu işte: taşınır', () async {
      final d = await synced();
      env.clock = env.clock.add(const Duration(minutes: 1));
      d.bridge.inbox.add(batchOf('t1', [taskIn('work', 'a1', at: env.clock, deleted: true)]));
      await d.sync.syncNow();
      d.bridge.inbox.add(batchOf('t2', [sharedTask('own1', 'L1', 'a1', at: env.clock, title: 'Taşındı')]));
      await d.sync.syncNow();
      await d.settle();
      expect(d.app.tasks.singleWhere((t) => t.id == 'a1').listId, 'shared:own1:L1');
      expect(d.bridge.pushed, isEmpty);
    });

    test('özel → paylaşılan, canlı kayıt önceki toplu işte: bekler, silme işareti gelince taşınır, silinmez', () async {
      final d = await synced();
      env.clock = env.clock.add(const Duration(minutes: 1));
      d.bridge.inbox.add(batchOf('t1', [sharedTask('own1', 'L1', 'a1', at: env.clock, title: 'Taşındı')]));
      await d.sync.syncNow();
      await d.settle();
      expectLocalKept(d);

      d.bridge.inbox.add(batchOf('t2', [taskIn('work', 'a1', at: env.clock, deleted: true)]));
      await d.sync.syncNow();
      await d.settle();
      final t = d.app.tasks.singleWhere((t) => t.id == 'a1');
      expect(t.listId, 'shared:own1:L1');
      expect(t.title, 'Taşındı');
      expect(d.sync.index['task:a1']!.zone, const ZoneRef.shared('own1', 'list-L1'));
      expect(d.sync.index['task:a1']!.deleted, isFalse);
      expectLoggedLocal(d);
      expect(d.bridge.pushed, isEmpty);
    });

    for (final split in [true, false]) {
      final how = split ? 'ayrı toplu işlerde' : 'aynı toplu işte';
      test('kirli yerel + meşru özel → paylaşılan taşıma ($how): birleştirilmez, yerel sürüm çakışma günlüğünde', () async {
        final d = await synced();
        env.clock = env.clock.add(const Duration(minutes: 1));
        final local = d.app.tasks.singleWhere((t) => t.id == 'a1');
        d.app.upsertTask(local.copyWith(done: true, subtasks: const [SubTask(id: 's1', title: 'Gizli')]));
        env.clock = env.clock.add(const Duration(minutes: 1));
        final moved = sharedTask('own1', 'L1', 'a1', at: env.clock, title: 'Taşındı');
        final tomb = taskIn('work', 'a1', at: env.clock, deleted: true);
        if (split) {
          d.bridge.inbox.add(batchOf('t1', [moved]));
          await d.sync.syncNow();
          d.bridge.inbox.add(batchOf('t2', [tomb]));
        } else {
          d.bridge.inbox.add(batchOf('t1', [moved, tomb]));
        }
        await d.sync.syncNow();
        await d.settle();
        final t = d.app.tasks.singleWhere((t) => t.id == 'a1');
        expect(t.listId, 'shared:own1:L1');
        expect(t.title, 'Taşındı');
        expect(t.done, isFalse);
        expect(t.subtasks, isEmpty);
        expect(d.bridge.pushed.where((r) => r.zone.isShared), isEmpty);
        expect(d.sync.index['task:a1']!.dirty, isFalse);
        final copy = d.sync.conflicts.copies.singleWhere((c) => c.key == 'task:a1');
        final kept = TaskItem.fromJson(copy.payload.cast<String, Object?>());
        expect(kept.done, isTrue);
        expect(kept.subtasks.single.title, 'Gizli');
      });
    }

    /// st1 in the shared list L1 here.
    Future<Device> inShared() async {
      final d = await env.boot();
      await d.sync.start();
      d.bridge.inbox.add(batchOf('t0', [sharedList('own1', 'L1'), sharedTask('own1', 'L1', 'st1')]));
      await d.sync.syncNow();
      d.bridge.pushed.clear();
      return d;
    }

    test('paylaşılan → özel, canlı kayıt önce gelir: silme işareti beklenmeden hemen taşınır (yedinci dalga F1)',
        () async {
      final d = await inShared();
      env.clock = env.clock.add(const Duration(minutes: 5));
      d.bridge.inbox.add(batchOf('t1', [taskIn('home', 'st1', at: env.clock, title: 'Taşındı')]));
      await d.sync.syncNow();
      await d.settle();
      final t = d.app.tasks.singleWhere((t) => t.id == 'st1');
      expect(t.listId, 'home');
      expect(t.title, 'Taşındı');
      expect(d.sync.index['task:st1']!.zone, const ZoneRef.private('list-home'));
      // The shared version here differed: it is in the conflict log.
      final copy = d.sync.conflicts.copies.singleWhere((c) => c.key == 'task:st1');
      expect(TaskItem.fromJson(copy.payload.cast<String, Object?>()).title, 'Ortak görev');

      // The tombstone that comes later changes nothing.
      d.bridge.inbox.add(batchOf('t2', [sharedTombstone('own1', 'L1', 'st1', env.clock)]));
      await d.sync.syncNow();
      await d.settle();
      expect(d.app.tasks.singleWhere((t) => t.id == 'st1').listId, 'home');
      expect(d.bridge.pushed.where((r) => r.zone.isShared && !r.deleted), isEmpty);
    });

    test('silme işareti hiç gelmezse de taşınmış kalır; 30 gün sonra günlüğe başka kopya düşmez', () async {
      final d = await inShared();
      env.clock = env.clock.add(const Duration(minutes: 5));
      d.bridge.inbox.add(batchOf('t1', [taskIn('home', 'st1', at: env.clock, title: 'Taşındı')]));
      await d.sync.syncNow();
      expect(d.sync.conflicts.copies, hasLength(1));

      env.clock = env.clock.add(const Duration(days: 31));
      d.bridge.inbox.add(batchOf('t2', [sharedList('own1', 'L1')]));
      await d.sync.syncNow();
      await d.settle();
      expect(d.app.tasks.singleWhere((t) => t.id == 'st1').listId, 'home');
      expect(d.sync.conflicts.copies, hasLength(1));
    });
  });

  group('F2 (son düzeltme): paylaşım durumu yüklenmeden gelen toplu iş', () {
    test('toplu iş paylaşım belgeleri okunana kadar bekler; kendi paylaşılan listesinden gelen kayıt bekler', () async {
      final d = await synced();
      var loaded = false;
      final shares = Completer<void>();
      d.sync
        ..isListShared = ((id) => loaded && id == 'home')
        ..sharesLoaded = shares.future;
      env.clock = env.clock.add(const Duration(minutes: 1));
      d.bridge.inbox.add(batchOf('t1', [taskIn('home', 'a1', at: env.clock, title: 'Katılımcı')]));
      final round = d.sync.syncNow();
      await d.settle();
      loaded = true;
      shares.complete();
      await round;
      await d.settle();
      expectLocalKept(d);
      expect(d.sync.conflicts.copies, isEmpty);
    });

    test('paylaşım belgeleri okunamazsa kendi listeleri arasındaki geçiş de bekler', () async {
      final d = await synced();
      final shares = Completer<void>()..future.ignore();
      shares.completeError(StateError('unreadable'));
      d.sync
        ..isListShared = ((id) => false)
        ..sharesLoaded = shares.future;
      env.clock = env.clock.add(const Duration(minutes: 1));
      d.bridge.inbox.add(batchOf('t1', [taskIn('home', 'a1', at: env.clock, title: 'Taşındı')]));
      await d.sync.syncNow();
      await d.settle();
      expectLocalKept(d);
      expect(d.bridge.pushed, isEmpty);

      // The tombstone of the move in 'work' comes: it moves.
      d.bridge.inbox.add(batchOf('t2', [taskIn('work', 'a1', at: env.clock, deleted: true)]));
      await d.sync.syncNow();
      await d.settle();
      expect(d.app.tasks.singleWhere((t) => t.id == 'a1').listId, 'home');
    });
  });
}
