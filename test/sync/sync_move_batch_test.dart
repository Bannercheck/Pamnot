import 'package:flutter_test/flutter_test.dart';
import 'package:pamnot/features/sync/sync_bridge.dart';
import 'package:pamnot/features/sync/zone_ref.dart';

import '../support/sync_harness.dart';
import '../support/sync_records.dart';
import '../support/sync_test_env.dart';

/// Second final fix wave F1: a task moved to another list arrives on the
/// other device as a live record in its new zone and a tombstone in the zone
/// it left, in either order, often in the same batch.
void main() {
  final env = SyncTestEnv()..install();

  /// A device with task a1 in 'work', already in iCloud.
  Future<Device> synced() async {
    final d = await env.boot();
    d.addTask('a1', title: 'Yerel');
    await d.sync.start();
    d.bridge.inbox.add(IncomingBatch(token: 't0', sent: d.sync.index.dirtyKeys.toList()));
    await d.sync.syncNow();
    d.bridge.pushed.clear();
    return d;
  }

  group('F1: aynı toplu işte taşıma ve silme işareti', () {
    for (final movedFirst in [true, false]) {
      final order = movedFirst ? '[yeni bölge, silme işareti]' : '[silme işareti, yeni bölge]';
      test('$order sırası: görev silinmez, yeni listeye geçer', () async {
        final d = await synced();
        env.clock = env.clock.add(const Duration(minutes: 1));
        final moved = taskIn('home', 'a1', at: env.clock, title: 'Taşındı');
        final tomb = taskIn('work', 'a1', at: env.clock, deleted: true);
        d.bridge.inbox.add(batchOf('t1', movedFirst ? [moved, tomb] : [tomb, moved]));
        await d.sync.syncNow();
        await d.settle();
        final t = d.app.tasks.singleWhere((t) => t.id == 'a1');
        expect(t.listId, 'home');
        expect(t.title, 'Taşındı');
        expect(d.sync.index['task:a1']!.zone, const ZoneRef.private('list-home'));
        expect(d.sync.index['task:a1']!.deleted, isFalse);
        expect(d.bridge.pushed, isEmpty);
      });
    }

    test('silme işareti ile listesi henüz gelmemiş taşınan kayıt: görev eski yerinde kalır, liste gelince taşınır',
        () async {
      final d = await synced();
      env.clock = env.clock.add(const Duration(minutes: 1));
      d.bridge.inbox.add(batchOf('t1', [
        taskIn('work', 'a1', at: env.clock, deleted: true),
        taskIn('P1', 'a1', at: env.clock),
      ]));
      await d.sync.syncNow();
      expect(d.app.tasks.singleWhere((t) => t.id == 'a1').listId, 'work');
      d.bridge.inbox.add(batchOf('t2', [privateList('P1')]));
      await d.sync.syncNow();
      await d.settle();
      expect(d.app.tasks.singleWhere((t) => t.id == 'a1').listId, 'P1');
      expect(d.bridge.pushed, isEmpty);
    });
  });

  group('F1: taşıyanın ikinci cihazı ve eski ortak bölgedeki eşzamanlı düzenleme', () {
    /// This account's second device: st1 was in the shared list L1; the
    /// first device moved it to 'home'.
    Future<Device> afterMove() async {
      final d = await env.boot();
      await d.sync.start();
      d.bridge.inbox.add(batchOf('t1', [sharedList('own1', 'L1'), sharedTask('own1', 'L1', 'st1')]));
      await d.sync.syncNow();
      env.clock = env.clock.add(const Duration(minutes: 5));
      d.bridge.inbox.add(batchOf('t2', [
        taskIn('home', 'st1', at: env.clock, title: 'Taşındı'),
        sharedTombstone('own1', 'L1', 'st1', env.clock),
      ]));
      await d.sync.syncNow();
      expect(d.app.tasks.singleWhere((t) => t.id == 'st1').listId, 'home');
      // Seventh final fix wave F1: the shared version here, which differs,
      // is in the conflict log.
      expect(d.sync.conflicts.copies.where((c) => c.key == 'task:st1'), hasLength(1));
      d.bridge.pushed.clear();
      return d;
    }

    test('taşımadan önceki tarihli düzenleme görevi geri almaz; kopya çakışma günlüğüne; silme işareti gönderilmez',
        () async {
      final d = await afterMove();
      final stale = sharedTask('own1', 'L1', 'st1', at: env.clock.subtract(const Duration(minutes: 1)), title: 'Bob');
      d.bridge.inbox.add(batchOf('t3', [stale]));
      await d.sync.syncNow();
      await d.settle();
      final t = d.app.tasks.singleWhere((t) => t.id == 'st1');
      expect(t.listId, 'home');
      expect(t.title, 'Taşındı');
      expect(d.sync.index['task:st1']!.zone, const ZoneRef.private('list-home'));
      expect(d.sync.conflicts.copies.where((c) => c.key == 'task:st1'), hasLength(2));
      expect(d.bridge.pushed, isEmpty);

      // The first device's tombstone for the copy that came back changes nothing here.
      env.clock = env.clock.add(const Duration(minutes: 1));
      d.bridge.inbox.add(batchOf('t4', [sharedTombstone('own1', 'L1', 'st1', env.clock)]));
      await d.sync.syncNow();
      expect(d.app.tasks.singleWhere((t) => t.id == 'st1').listId, 'home');
    });

    test('taşımadan sonra tarihli düzenleme de görevi geri almaz (beşinci dalga F1; son düzeltme F1: bekler)',
        () async {
      final d = await afterMove();
      env.clock = env.clock.add(const Duration(minutes: 1));
      d.bridge.inbox.add(batchOf('t3', [sharedTask('own1', 'L1', 'st1', at: env.clock, title: 'Bob')]));
      await d.sync.syncNow();
      final t = d.app.tasks.singleWhere((t) => t.id == 'st1');
      expect(t.listId, 'home');
      expect(t.title, 'Taşındı');
      // Parked: the tombstone in 'home' never comes, so it waits (only the
      // copy of the move is in the log).
      expect(d.sync.conflicts.copies, hasLength(1));

      // A later tombstone in its own zone replaces the parked version.
      env.clock = env.clock.add(const Duration(minutes: 1));
      d.bridge.inbox.add(batchOf('t4', [sharedTombstone('own1', 'L1', 'st1', env.clock)]));
      await d.sync.syncNow();
      expect(d.app.tasks.singleWhere((t) => t.id == 'st1').listId, 'home');
      expect(d.app.tasks.singleWhere((t) => t.id == 'st1').title, 'Taşındı');
      expect(d.bridge.pushed.where((r) => r.zone.isShared), isEmpty);
    });

    test('görülen taşıma 30 gün sonra unutulur', () async {
      final d = await afterMove();
      await d.app.flush();
      expect(d.store.data['sync_state'], contains('seenLeft'));
      d.sync.dispose();
      env.clock = env.clock.add(const Duration(days: 31));
      d.sync = d.newSync();
      await d.sync.start();
      expect(d.store.data['sync_state'], isNot(contains('seenLeft')));
    });
  });

  test('F3 (üçüncü dalga): reddedilecek bayat kopya, görevin şimdiki bölgesindeki gerçek silme işaretini atlatmaz',
      () async {
    final d = await synced();
    // Moved here from 'work' to 'home'; iCloud has it in 'home'.
    env.clock = env.clock.add(const Duration(minutes: 1));
    d.app.upsertTask(d.app.tasks.singleWhere((t) => t.id == 'a1').copyWith(listId: 'home'));
    await d.settle();
    d.bridge.inbox.add(IncomingBatch(token: 't1', sent: d.sync.index.dirtyKeys.toList()));
    await d.sync.syncNow();
    expect(d.sync.index['task:a1']!.zone, const ZoneRef.private('list-home'));

    // Another device deletes it in 'home'; a stale copy from before the move
    // comes back into 'work' in the same batch, dated later.
    env.clock = env.clock.add(const Duration(minutes: 1));
    final tomb = taskIn('home', 'a1', at: env.clock, deleted: true);
    final stale = taskIn('work', 'a1', at: env.clock.add(const Duration(seconds: 1)), title: 'Bayat');
    d.bridge.inbox.add(batchOf('t2', [stale, tomb]));
    await d.sync.syncNow();
    await d.settle();
    expect(d.app.tasks.where((t) => t.id == 'a1'), isEmpty);
    expect(d.sync.index['task:a1']!.deleted, isTrue);
  });
}
