import 'package:flutter_test/flutter_test.dart';
import 'package:pamnot/features/sync/sync_bridge.dart';
import 'package:pamnot/state/app_controller.dart';

import '../support/sync_harness.dart';
import '../support/sync_records.dart';
import '../support/sync_test_env.dart';

/// Second final fix wave F2: an unreadable `lists` document moves no task
/// and sends nothing for lists or tasks.
void main() {
  final env = SyncTestEnv()..install();

  test('bozuk lists belgesi: görevler listesini korur, iCloud\'a görev ya da silme işareti gitmez, dizin unutulmaz',
      () async {
    final d = await env.boot();
    d.addTask('c1');
    await d.sync.start();
    d.bridge.inbox.add(batchOf('t1', [sharedList('own1', 'L1'), sharedTask('own1', 'L1', 'st1')]));
    await d.sync.syncNow();
    d.bridge.inbox.add(IncomingBatch(token: 't2', sent: d.sync.index.dirtyKeys.toList()));
    await d.sync.syncNow();
    await d.app.flush();
    d.dispose();
    env.devices.remove(d);

    const broken = '{"items": [{"id": "work", "name": "İş"';
    d.store.data['lists'] = broken;
    final bridge = d.bridge..pushed.clear();
    for (var launch = 0; launch < 2; launch++) {
      final e = await env.boot(bridge: bridge, store: d.store);
      expect(e.app.unreadableSlices, contains(Slice.lists));
      expect(e.app.tasks.singleWhere((t) => t.id == 'c1').listId, 'work');
      expect(e.app.tasks.singleWhere((t) => t.id == 'st1').listId, 'shared:own1:L1');
      await e.sync.start();
      e.app.upsertTask(e.app.tasks.singleWhere((t) => t.id == 'c1').copyWith(title: 'Değişti'));
      await e.settle();
      await e.app.flush();
      expect(bridge.pushed.where((r) => r.type.name == 'task' || r.type.name == 'list'), isEmpty);
      expect(e.sync.index['task:c1'], isNotNull);
      expect(e.sync.index['task:st1'], isNotNull);
      expect(e.sync.index['list:work'], isNotNull);
      expect(e.store.data['lists'], broken);
      expect(e.store.data['tasks'], contains('"list":"work"'));
      e.dispose();
      env.devices.remove(e);
    }
  });
}
