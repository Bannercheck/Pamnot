import 'package:flutter_test/flutter_test.dart';
import 'package:pamnot/features/sync/sync_archive.dart';
import 'package:pamnot/features/sync/sync_archives.dart';

import '../support/sync_harness.dart';
import '../support/sync_records.dart';
import '../support/sync_test_env.dart';

/// Second final fix wave F5 (5): the counts on an archive card are what a
/// restore brings back; lists shared by other people, and their tasks, are
/// not counted.
void main() {
  final env = SyncTestEnv()..install();

  test('arşiv kartındaki görev sayısı paylaşılan listenin görevlerini saymaz', () async {
    final d = await env.boot();
    d.addTask('own');
    await d.sync.start();
    d.bridge.inbox.add(batchOf('t1', [sharedList('own1', 'L1'), sharedTask('own1', 'L1', 'st1')]));
    await d.sync.syncNow();
    expect(d.app.tasks.map((t) => t.id), containsAll(['own', 'st1']));

    await archiveLocalData(d.app, d.meetings, env.clock);
    final entry = (await SyncArchives(d.store).load()).single;
    expect(entry.count('tasks'), 1);
    expect(entry.count('lists'), d.app.lists.where((l) => !l.id.startsWith('shared:')).length);
  });
}
