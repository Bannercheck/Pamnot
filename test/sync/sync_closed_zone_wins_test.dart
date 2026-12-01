import 'package:flutter_test/flutter_test.dart';
import 'package:pamnot/features/sync/sync_bridge.dart';
import 'package:pamnot/features/sync/zone_ref.dart';
import 'package:pamnot/models/task.dart';

import '../support/sync_harness.dart';
import '../support/sync_records.dart';
import '../support/sync_test_env.dart';

/// Seventh final fix wave F1/F2: a live record in a zone nobody else sees
/// (this user's unshared private list) is trusted and always wins over a
/// record of the same key from a zone others see; a record taken into a
/// zone others see is never merged and the version here goes to the
/// conflict log.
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

  List<String> loggedTitles(Device d, String key) => [
    for (final c in d.sync.conflicts.copies)
      if (c.key == key) TaskItem.fromJson(c.payload.cast<String, Object?>()).title,
  ];

  void expectHomeWins(Device d) {
    final t = d.app.tasks.singleWhere((t) => t.id == 'a1');
    expect(t.listId, 'home');
    expect(t.title, 'Evde');
    expect(d.sync.index['task:a1']!.zone, const ZoneRef.private('list-home'));
    expect(d.bridge.pushed.where((r) => r.zone.isShared && !r.deleted), isEmpty);
    expect(loggedTitles(d, 'task:a1'), contains('Saldırgan'));
  }

  /// Nothing waits: 31 days later no parked copy expires into the log.
  Future<void> expectNothingParked(Device d) async {
    final before = d.sync.conflicts.copies.length;
    env.clock = env.clock.add(const Duration(days: 31));
    d.bridge.inbox.add(batchOf('later', [sharedList('own1', 'L1')]));
    await d.sync.syncNow();
    await d.settle();
    expect(d.sync.conflicts.copies.length, before);
    expect(d.app.tasks.singleWhere((t) => t.id == 'a1').listId, 'home');
  }

  group('F1: kapalı bölgeden gelen canlı kayıt açık bölgeden gelen kaydı geçersiz kılar', () {
    test('saldırgan kaydı park, ayrı işte work işareti (take), sonra home kaydı: home kazanır', () async {
      final d = await synced();
      env.clock = env.clock.add(const Duration(minutes: 1));
      d.bridge.inbox.add(batchOf('t1', [sharedTask('own1', 'L1', 'a1', at: env.clock, title: 'Saldırgan')]));
      await d.sync.syncNow();
      env.clock = env.clock.add(const Duration(minutes: 1));
      d.bridge.inbox.add(batchOf('t2', [taskIn('work', 'a1', at: env.clock, deleted: true)]));
      await d.sync.syncNow();
      // Taken as it came; the version here is in the conflict log.
      expect(loggedTitles(d, 'task:a1'), ['Yerel']);
      d.bridge.inbox.add(batchOf('t3', [taskIn('home', 'a1', at: env.clock, title: 'Evde')]));
      await d.sync.syncNow();
      await d.settle();
      expectHomeWins(d);
      await expectNothingParked(d);
    });

    for (final homeFirst in [true, false]) {
      final order = homeFirst ? '[home, işaret]' : '[işaret, home]';
      test('park edilmiş saldırgan kaydı + aynı işte $order: düşürülür, günlüğe yazılır', () async {
        final d = await synced();
        env.clock = env.clock.add(const Duration(minutes: 1));
        d.bridge.inbox.add(batchOf('t1', [sharedTask('own1', 'L1', 'a1', at: env.clock, title: 'Saldırgan')]));
        await d.sync.syncNow();
        env.clock = env.clock.add(const Duration(minutes: 1));
        final home = taskIn('home', 'a1', at: env.clock, title: 'Evde');
        final tomb = taskIn('work', 'a1', at: env.clock, deleted: true);
        d.bridge.inbox.add(batchOf('t2', homeFirst ? [home, tomb] : [tomb, home]));
        await d.sync.syncNow();
        await d.settle();
        expectHomeWins(d);
        await expectNothingParked(d);
      });
    }

    for (final attackerLast in [true, false]) {
      final order = attackerLast ? 'saldırgan sonda' : 'saldırgan başta';
      test('aynı toplu işte saldırgan + işaret + home ($order): home kazanır', () async {
        final d = await synced();
        env.clock = env.clock.add(const Duration(minutes: 1));
        final attacker = sharedTask(
          'own1',
          'L1',
          'a1',
          at: env.clock.add(const Duration(hours: 1)),
          title: 'Saldırgan',
        );
        final home = taskIn('home', 'a1', at: env.clock, title: 'Evde');
        final tomb = taskIn('work', 'a1', at: env.clock, deleted: true);
        d.bridge.inbox.add(batchOf('t1', attackerLast ? [tomb, home, attacker] : [attacker, tomb, home]));
        await d.sync.syncNow();
        await d.settle();
        expectHomeWins(d);
        await expectNothingParked(d);
      });
    }

    test('paylaşılan bölgedeki görev, kapalı bölgeden gelen kayıtla hemen taşınır', () async {
      final d = await env.boot();
      await d.sync.start();
      d.bridge.inbox.add(batchOf('t0', [sharedList('own1', 'L1'), sharedTask('own1', 'L1', 'st1')]));
      await d.sync.syncNow();
      d.bridge.pushed.clear();
      env.clock = env.clock.add(const Duration(minutes: 5));
      d.bridge.inbox.add(batchOf('t1', [taskIn('home', 'st1', at: env.clock, title: 'Taşındı')]));
      await d.sync.syncNow();
      await d.settle();
      final t = d.app.tasks.singleWhere((t) => t.id == 'st1');
      expect(t.listId, 'home');
      expect(t.title, 'Taşındı');
      expect(d.sync.index['task:st1']!.zone, const ZoneRef.private('list-home'));
      expect(loggedTitles(d, 'task:st1'), ['Ortak görev']);
    });
  });

  group('F2: açık bölgeye her geçiş olduğu gibi alınır', () {
    test('açık → açık (paylaşılan → kendi paylaştığı liste): birleştirilmez, yerel sürüm günlükte', () async {
      final d = await env.boot();
      await d.sync.start();
      d.bridge.inbox.add(batchOf('t0', [sharedList('own1', 'L1'), sharedTask('own1', 'L1', 'st1')]));
      await d.sync.syncNow();
      d.sync.isListShared = (id) => id == 'home';
      env.clock = env.clock.add(const Duration(minutes: 1));
      final local = d.app.tasks.singleWhere((t) => t.id == 'st1');
      d.app.upsertTask(
        local.copyWith(
          subtasks: const [SubTask(id: 's1', title: 'Benim')],
        ),
      );
      env.clock = env.clock.add(const Duration(minutes: 1));
      d.bridge.pushed.clear();
      d.bridge.inbox.add(
        batchOf('t1', [
          sharedTombstone('own1', 'L1', 'st1', env.clock),
          taskIn('home', 'st1', at: env.clock, title: 'Taşındı'),
        ]),
      );
      await d.sync.syncNow();
      await d.settle();
      final t = d.app.tasks.singleWhere((t) => t.id == 'st1');
      expect(t.listId, 'home');
      expect(t.title, 'Taşındı');
      expect(t.subtasks, isEmpty);
      final copy = d.sync.conflicts.copies.singleWhere((c) => c.key == 'task:st1');
      expect(TaskItem.fromJson(copy.payload.cast<String, Object?>()).subtasks.single.title, 'Benim');
    });
  });
}
