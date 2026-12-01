import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pamnot/features/sync/remote_batch.dart';
import 'package:pamnot/features/sync/sync_bridge.dart';
import 'package:pamnot/features/sync/zone_ref.dart';
import 'package:pamnot/models/task.dart';
import 'package:pamnot/models/task_list.dart';
import 'package:pamnot/state/app_controller.dart';

import '../support/sync_harness.dart';
import '../support/sync_records.dart';
import '../support/sync_test_env.dart';

/// Third final fix wave F1: an unreadable `lists` document is backed up
/// once, the lists are rebuilt (ready-made ones plus a placeholder for every
/// list id the tasks and the sync index know) and written at once; no task
/// is ever moved to another list by itself, and a placeholder never goes to
/// iCloud, so the real list record always wins.
void main() {
  final env = SyncTestEnv()..install();

  const broken = '{"items": [{"id": "work", "name": "İş"';

  Iterable<String> backups(Device d) => d.store.data.keys.where((k) => k.startsWith('unreadable_lists_'));

  /// A device whose tasks are in 'work', the custom list 'C1' and the
  /// shared list L1, all in iCloud; then its lists document breaks.
  Future<Device> brokenDevice() async {
    final d = await env.boot();
    d.app.applyRemote(RemoteBatch(lists: [const TaskList(id: 'C1', name: 'Kitaplar', order: 7)]));
    d.addTask('c1');
    d.addTask('k1', listId: 'C1');
    await d.sync.start();
    d.bridge.inbox.add(batchOf('t1', [sharedList('own1', 'L1'), sharedTask('own1', 'L1', 'st1'), privateList('P1')]));
    await d.sync.syncNow();
    d.bridge.inbox.add(IncomingBatch(token: 't2', sent: d.sync.index.dirtyKeys.toList()));
    await d.sync.syncNow();
    await d.app.flush();
    d.dispose();
    env.devices.remove(d);
    d.store.data['lists'] = broken;
    d.bridge.pushed.clear();
    return d;
  }

  test('açılış: ham belge bir kez yedeklenir, listeler yer tutucularla yeniden kurulur ve hemen yazılır; görev taşınmaz',
      () async {
    final old = await brokenDevice();
    final e = await env.boot(bridge: old.bridge, store: old.store);
    expect(e.app.unreadableSlices, contains(Slice.lists));
    expect(backups(e), hasLength(1));
    expect(e.store.data[backups(e).single], broken);
    final byId = {for (final l in e.app.lists) l.id: l};
    expect(byId.keys, containsAll(['personal', 'work', 'school', 'shopping', 'home', 'C1', 'shared:own1:L1']));
    expect(byId['C1']!.name, 'Kurtarılan liste');
    expect(byId['C1']!.recovered, isTrue);
    expect(byId['shared:own1:L1']!.name, 'Kurtarılan liste');
    expect(byId['work']!.recovered, isTrue);
    expect({for (final t in e.app.tasks) t.id: t.listId}, {'c1': 'work', 'k1': 'C1', 'st1': 'shared:own1:L1'});
    // Written at once: the document is readable again.
    final doc = jsonDecode(e.store.data['lists']!) as Map;
    expect([for (final l in doc['items'] as List) (l as Map)['id']], containsAll(['C1', 'shared:own1:L1']));
  });

  test('eşitleme: dizindeki liste için de yer tutucu kurulur; bu oturumda liste kaydı gitmez, görevler taranır',
      () async {
    final old = await brokenDevice();
    final e = await env.boot(bridge: old.bridge, store: old.store);
    await e.sync.start();
    expect(e.app.lists.map((l) => l.id), contains('P1'));
    e.app.upsertTask(e.app.tasks.singleWhere((t) => t.id == 'k1').copyWith(title: 'Değişti'));
    await e.settle();
    final sent = e.bridge.pushed;
    expect(sent.where((r) => r.type == RecordType.list), isEmpty);
    expect(sent.where((r) => r.deleted), isEmpty);
    expect(recordKeys(sent), {'task:k1'});
    expect(sent.single.zone.toString(), contains('list-C1'));
    expect(e.sync.index['list:C1'], isNotNull);
    expect(e.sync.index['list:C1']!.deleted, isFalse);
  });

  test('sonda (a): bozuk lists + gelen tek görev kaydı hiçbir görevi Kişisel\'e taşımaz', () async {
    final old = await brokenDevice();
    final e = await env.boot(bridge: old.bridge, store: old.store);
    await e.sync.start();
    e.bridge.inbox.add(batchOf('t3', [taskIn('work', 'r1')]));
    await e.sync.syncNow();
    await e.settle();
    await e.app.flush();
    expect({for (final t in e.app.tasks) t.id: t.listId},
        {'c1': 'work', 'k1': 'C1', 'st1': 'shared:own1:L1', 'r1': 'work'});
    expect(e.store.data['tasks'], isNot(contains('"list":"personal"')));
    expect(e.bridge.pushed.where((r) => r.type == RecordType.list || r.deleted), isEmpty);
  });

  test('sonda (b) ve yeniden başlatma: eklenen liste kalır, yeni yedek alınmaz, sonraki açılış normaldir, yer tutucu gitmez',
      () async {
    final old = await brokenDevice();
    final e = await env.boot(bridge: old.bridge, store: old.store);
    await e.sync.start();
    final added = e.app.addList('Yeni');
    await e.settle();
    await e.app.flush();
    e.dispose();
    env.devices.remove(e);

    final f = await env.boot(bridge: old.bridge, store: old.store);
    expect(f.app.unreadableSlices, isEmpty);
    expect(backups(f), hasLength(1));
    expect(f.app.lists.map((l) => l.id), containsAll([added.id, 'C1', 'P1', 'shared:own1:L1']));
    expect(f.app.lists.singleWhere((l) => l.id == 'C1').recovered, isTrue);
    old.bridge.pushed.clear();
    await f.sync.start();
    await f.settle();
    // The list added by the user goes; the placeholders never do.
    expect(recordKeys(f.bridge.pushed.where((r) => r.type == RecordType.list)), {'list:${added.id}'});
    expect(f.bridge.pushed.where((r) => r.deleted), isEmpty);
    expect(f.sync.index['list:C1']!.deleted, isFalse);
  });

  test('uzak liste kaydı yer tutucuyu ezer; yerelde adı değişen yer tutucu ise gerçek liste olur', () async {
    final old = await brokenDevice();
    final e = await env.boot(bridge: old.bridge, store: old.store);
    await e.sync.start();
    e.bridge.inbox.add(batchOf('t3', [privateList('C1')]));
    await e.sync.syncNow();
    await e.settle();
    final c1 = e.app.lists.singleWhere((l) => l.id == 'C1');
    expect((c1.name, c1.recovered), ('Özel', false));
    expect(e.app.tasks.singleWhere((t) => t.id == 'k1').listId, 'C1');

    final p1 = e.app.lists.singleWhere((l) => l.id == 'P1');
    expect(p1.copyWith(order: 40).recovered, isTrue);
    expect(p1.copyWith(name: 'Bahçe').recovered, isFalse);
  });

  group('genel kural: görev kendiliğinden başka listeye taşınmaz', () {
    test('applyRemote: listesi silinen görev yer tutucu listede kalır', () async {
      final d = await env.boot();
      d.app.applyRemote(RemoteBatch(lists: [const TaskList(id: 'C2', name: 'Spor', order: 8)]));
      d.addTask('a1', listId: 'C2');
      d.app.applyRemote(const RemoteBatch(removedLists: {'C2'}));
      expect(d.app.tasks.single.listId, 'C2');
      final l = d.app.lists.singleWhere((l) => l.id == 'C2');
      expect((l.name, l.recovered), ('Kurtarılan liste', true));
    });

    test('upsertTask: listesi yerelde olmayan görev için yer tutucu kurulur', () async {
      final d = await env.boot();
      d.app.upsertTask(TaskItem(id: 'u1', title: 'x', createdAt: created, listId: 'gone'));
      expect(d.app.tasks.single.listId, 'gone');
      expect(d.app.lists.singleWhere((l) => l.id == 'gone').recovered, isTrue);
    });
  });
}
