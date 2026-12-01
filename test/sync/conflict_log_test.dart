import 'package:flutter_test/flutter_test.dart';
import 'package:pamnot/data/store.dart';
import 'package:pamnot/features/sync/conflict_log.dart';
import 'package:pamnot/features/sync/zone_ref.dart';

void main() {
  final t0 = DateTime.utc(2026, 11, 27, 10);

  ConflictCopy copy(int i) => ConflictCopy(
    key: 'task:t$i',
    type: RecordType.task,
    at: t0.add(Duration(minutes: i)),
    localUpdatedAt: t0.add(Duration(seconds: i)),
    remoteUpdatedAt: t0.add(Duration(seconds: i + 1)),
    payload: {'id': 't$i', 'title': 'Görev $i'},
  );

  test('51 kopya eklenince 50 kalır, en eski düşer; yeniden yüklemede sıra aynı', () async {
    final store = MemoryStore();
    final log = ConflictLog(store);
    var notified = 0;
    log.addListener(() => notified++);
    for (var i = 0; i < 51; i++) {
      await log.add(copy(i));
    }
    expect(notified, 51);
    expect(log.copies, hasLength(ConflictLog.limit));
    expect(log.copies.first.key, 'task:t50', reason: 'newest first');
    expect(log.copies.last.key, 'task:t1', reason: 't0 was the oldest and dropped');

    final again = ConflictLog(store);
    await again.load();
    expect(again.copies.map((c) => c.key), log.copies.map((c) => c.key));
    final c = again.copies.first;
    expect(c.type, RecordType.task);
    expect(c.at, t0.add(const Duration(minutes: 50)));
    expect(c.localUpdatedAt, t0.add(const Duration(seconds: 50)));
    expect(c.remoteUpdatedAt, t0.add(const Duration(seconds: 51)));
    expect(c.payload, {'id': 't50', 'title': 'Görev 50'});

    await again.clear();
    expect(again.copies, isEmpty);
    final cleared = ConflictLog(store);
    await cleared.load();
    expect(cleared.copies, isEmpty);
  });

  test('bozuk belge boş günlük demektir', () async {
    for (final doc in ['{', '"x"', '{"v":1}', '[1, {"key": 2}]']) {
      final log = ConflictLog(MemoryStore({ConflictLog.storeKey: doc}));
      await log.load();
      expect(log.copies, isEmpty, reason: doc);
    }
  });

  test('bozuk girdiler atlanır, sağlam olanlar okunur', () async {
    final store = MemoryStore();
    final log = ConflictLog(store);
    await log.add(copy(1));
    final good = store.data[ConflictLog.storeKey]!;
    store.data[ConflictLog.storeKey] = good.replaceFirst('[', '[{"key":"x","type":"nope"},');
    final again = ConflictLog(store);
    await again.load();
    expect(again.copies.map((c) => c.key), ['task:t1']);
  });
}
