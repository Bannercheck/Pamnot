import 'package:flutter_test/flutter_test.dart';
import 'package:pamnot/features/sync/sync_bridge.dart';

import '../support/sync_harness.dart';
import '../support/sync_records.dart';
import '../support/sync_test_env.dart';

/// Second final fix wave F3: the first download notifies nothing, in the
/// order the native side really delivers it: `start` returns before the
/// engine has fetched, the first `take` is empty and the batches come later
/// with an 'inbox' signal.
void main() {
  final env = SyncTestEnv()..install();

  const fetching = BridgeStatus(account: CloudAccount.available, me: '_me', fetching: true);
  const fetched = BridgeStatus(account: CloudAccount.available, me: '_me', initialFetchDone: true);

  test('yeni cihaz: start\'tan sonra boş gelen kutusu ilk indirmeyi bitmiş saymaz; ilk getirme bitince bildirim başlar',
      () async {
    final d = await env.boot();
    d.bridge.statusValue = const BridgeStatus(account: CloudAccount.available, me: '_me');
    final calls = <int>[];
    d.sync.onTasksApplied = (before, after) => calls.add(after.length);
    await d.sync.start();
    expect(d.bridge.takes, greaterThan(0));

    d.bridge.statusValue = fetching;
    d.bridge.inbox.add(batchOf('t1', [taskIn('work', 'r1')]));
    d.bridge.signal('inbox');
    await d.settle();
    d.bridge.inbox.add(batchOf('t2', [taskIn('work', 'r2')]));
    d.bridge.signal('inbox');
    await d.settle();
    expect(d.app.tasks.map((t) => t.id), containsAll(['r1', 'r2']));
    expect(calls, isEmpty);

    d.bridge.statusValue = fetched;
    d.bridge.signal('status');
    await d.settle();
    d.bridge.inbox.add(batchOf('t3', [taskIn('work', 'r3')]));
    d.bridge.signal('inbox');
    await d.settle();
    expect(calls, hasLength(1));
  });

  test('yeni kabul edilen paylaşım: o bölgenin ilk getirmesi bitene kadar ondan bildirim çıkmaz', () async {
    final d = await env.boot();
    final applied = <List<String>>[];
    d.sync.onTasksApplied = (before, after) {
      final had = {for (final t in before) t.id};
      applied.add([for (final t in after) if (!had.contains(t.id)) t.id]);
    };
    await d.sync.start();

    d.bridge.statusValue = fetching;
    d.bridge.inbox.add(batchOf('t1', [sharedList('own1', 'L1'), sharedTask('own1', 'L1', 's1')]));
    d.bridge.signal('inbox');
    await d.settle();
    d.bridge.inbox.add(batchOf('t2', [sharedTask('own1', 'L1', 's2'), taskIn('work', 'mine')]));
    d.bridge.signal('inbox');
    await d.settle();
    expect(d.app.tasks.map((t) => t.id), containsAll(['s1', 's2', 'mine']));
    expect(applied.expand((a) => a), isNot(contains('s1')));
    expect(applied.expand((a) => a), isNot(contains('s2')));
    expect(applied.expand((a) => a), contains('mine'));

    d.bridge.statusValue = fetched;
    d.bridge.signal('status');
    await d.settle();
    d.bridge.inbox.add(batchOf('t3', [sharedTask('own1', 'L1', 's3')]));
    d.bridge.signal('inbox');
    await d.settle();
    expect(applied.last, ['s3']);
  });

  test('BridgeStatus.fromWire initialFetchDone ve fetching alanlarını okur; yoksa false', () {
    final s = BridgeStatus.fromWire({'account': 'available', 'initialFetchDone': true, 'fetching': true});
    expect(s.initialFetchDone, isTrue);
    expect(s.fetching, isTrue);
    final t = BridgeStatus.fromWire({'account': 'available', 'initialFetchDone': 1});
    expect(t.initialFetchDone, isFalse);
    expect(t.fetching, isFalse);
  });

  test('boş take ile status arasında ilk getirme biterse son toplu iş bildirim üretmez (durum take\'ten önce okunur)',
      () async {
    final bridge = _RacingBridge();
    final d = await env.boot(bridge: bridge);
    bridge.statusValue = const BridgeStatus(account: CloudAccount.available, me: '_me');
    final calls = <int>[];
    d.sync.onTasksApplied = (before, after) => calls.add(after.length);
    await d.sync.start();

    bridge.statusValue = fetching;
    // The engine finishes its first fetch while the empty take is answered:
    // the last batch lands right after it and the status reads done.
    bridge.onEmptyTake = () {
      bridge.statusValue = fetched;
      bridge.inbox.add(batchOf('last', [taskIn('work', 'r9')]));
    };
    bridge.signal('inbox');
    await d.settle();
    // The native side signals the batch that arrived.
    bridge.signal('inbox');
    await d.settle();
    expect(d.app.tasks.map((t) => t.id), contains('r9'));
    expect(calls, isEmpty);

    // The next empty inbox, with the status read before it done, settles.
    bridge.signal('status');
    await d.settle();
    bridge.inbox.add(batchOf('next', [taskIn('work', 'r10')]));
    bridge.signal('inbox');
    await d.settle();
    expect(calls, hasLength(1));
  });
}

/// A bridge whose engine finishes its first fetch while an empty [take] is
/// being answered (Final fix F2).
class _RacingBridge extends LoggingSyncBridge {
  void Function()? onEmptyTake;

  @override
  Future<IncomingBatch> take({int max = 200}) async {
    final b = await super.take(max: max);
    if (b.token.isEmpty && onEmptyTake != null) {
      final hook = onEmptyTake!;
      onEmptyTake = null;
      hook();
    }
    return b;
  }
}
