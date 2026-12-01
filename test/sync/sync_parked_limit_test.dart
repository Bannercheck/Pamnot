import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import '../support/sync_harness.dart';
import '../support/sync_records.dart';
import '../support/sync_test_env.dart';

/// Second final fix wave F5 (3): records waiting for their list are kept
/// at most 30 days and at most 2000 of them; the rest go to the conflict
/// log, never silently away.
void main() {
  final env = SyncTestEnv()..install();

  List<Object?> parkedIn(Device d) =>
      (jsonDecode(d.store.data['sync_state']!) as Map)['parked'] as List<Object?>? ?? const [];

  test('30 günden uzun bekleyen kayıt çakışma günlüğüne yazılır ve bekleyenlerden çıkar', () async {
    final d = await env.boot();
    await d.sync.start();
    d.bridge.inbox.add(batchOf('t1', [taskIn('P1', 'old')]));
    await d.sync.syncNow();
    expect(parkedIn(d), hasLength(1));

    env.clock = env.clock.add(const Duration(days: 20));
    d.bridge.inbox.add(batchOf('t2', [taskIn('P2', 'young')]));
    await d.sync.syncNow();
    expect(parkedIn(d), hasLength(2));
    expect(d.sync.conflicts.copies, isEmpty);

    env.clock = env.clock.add(const Duration(days: 11));
    d.bridge.inbox.add(batchOf('t3', [privateList('P9')]));
    await d.sync.syncNow();
    expect(parkedIn(d), hasLength(1));
    expect(d.sync.conflicts.copies.map((c) => c.key), ['task:old']);
    expect(d.app.tasks.where((t) => t.id == 'old'), isEmpty);
  });

  test('2000\'den fazla bekleyen kayıt olursa en eskiler çakışma günlüğüne yazılır', () async {
    final d = await env.boot();
    await d.sync.start();
    d.bridge.inbox.add(batchOf('t1', [taskIn('P1', 'first')]));
    await d.sync.syncNow();
    env.clock = env.clock.add(const Duration(minutes: 1));
    d.bridge.inbox.add(batchOf('t2', [for (var i = 0; i < 2000; i++) taskIn('P1', 'n$i')]));
    await d.sync.syncNow();
    expect(parkedIn(d), hasLength(2000));
    expect(d.sync.conflicts.copies.map((c) => c.key), ['task:first']);
  });
}
