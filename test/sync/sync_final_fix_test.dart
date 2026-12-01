import 'package:flutter_test/flutter_test.dart';
import 'package:pamnot/features/sync/sync_bridge.dart';
import 'package:pamnot/features/sync/sync_controller.dart';
import 'package:pamnot/features/sync/zone_ref.dart';
import 'package:pamnot/state/app_controller.dart';

import '../support/sync_harness.dart';
import '../support/sync_records.dart';
import '../support/sync_test_env.dart';

/// Final fix wave: records that arrive before their list (F2), the first
/// download (T28), a private zone deleted from another device (F3), sending
/// after `signedIn` (F4) and an unreadable local document (F5). Records
/// leaving a zone (F6) are in sync_zone_move_test.dart.
void main() {
  final env = SyncTestEnv()..install();

  group('F2: listesinden önce gelen görev', () {
    test('paylaşılan listenin görevi liste kaydından önce gelirse bekletilir; hiçbir yere taşınmaz ve push edilmez',
        () async {
      final d = await env.boot();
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
      final d = await env.boot();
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
      final d = await env.boot();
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
      final d = await env.boot();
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
      final d = await env.boot();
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
      final d = await env.boot();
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
      expect(recordKeys(d.bridge.pushed), containsAll(['task:clean', 'task:dirty', 'list:work']));
    });
  });

  group('F4: signedIn', () {
    test('signedIn kabul edilince motor yeniden başlatılır (gönderme duraklaması kalkar)', () async {
      final d = await env.boot();
      await d.sync.start();
      expect(d.bridge.starts, [true]);
      d.bridge.inbox.add(const IncomingBatch(token: 't1', account: 'signedIn'));
      await d.sync.syncNow();
      expect(d.bridge.starts, [true, true]);
      expect(d.bridge.acked, contains('t1'));
      expect(d.sync.accountPrompt, isFalse);
    });

    test('signedIn başka bir kullanıcıyla gelirse motor başlatılmaz; soru sorulur', () async {
      final d = await env.boot();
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
      final d = await env.boot();
      d.addTask('a1', title: 'Gizli başlık');
      d.addTask('a2');
      await d.sync.start();
      d.bridge.inbox.add(IncomingBatch(token: 't0', sent: d.sync.index.dirtyKeys.toList()));
      await d.sync.syncNow();
      await d.app.flush();
      d.sync.dispose();
      d.meetings.dispose();
      d.app.dispose();
      env.devices.remove(d);

      const broken = '{"items": [{"id": "a1", "title": "Gizli başlık"';
      d.store.data['tasks'] = broken;
      env.printed.clear();
      final bridge = d.bridge..pushed.clear();
      final e = await env.boot(bridge: bridge, store: d.store);
      expect(e.app.unreadableSlices, {Slice.tasks});
      expect(env.printed.where((p) => p.contains('Gizli')), isEmpty);
      expect(env.printed.any((p) => p.contains('tasks')), isTrue);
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
      env.devices.remove(e);
      bridge.pushed.clear();
      final f = await env.boot(bridge: bridge, store: d.store);
      await f.sync.start();
      await f.settle();
      expect(f.app.unreadableSlices, isEmpty);
      expect(f.bridge.pushed.where((r) => r.deleted), isEmpty);
    });
  });
}
