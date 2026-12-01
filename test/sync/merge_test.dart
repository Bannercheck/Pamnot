import 'package:flutter_test/flutter_test.dart';
import 'package:pamnot/features/sync/merge.dart';
import 'package:pamnot/features/sync/record_index.dart';
import 'package:pamnot/features/sync/sync_record.dart';
import 'package:pamnot/features/sync/zone_ref.dart';
import 'package:pamnot/models/task.dart';

void main() {
  final created = DateTime.utc(2026, 11, 1, 8);
  DateTime at(int h, int m) => DateTime.utc(2026, 11, 27, h, m);
  const zone = ZoneRef.private('list-work');

  SyncRecord note(String text, DateTime updatedAt, {bool deleted = false}) => SyncRecord(
    type: RecordType.note,
    id: 'n1',
    zone: ZoneRef.personal,
    updatedAt: updatedAt,
    deleted: deleted,
    payload: deleted ? const {} : {'id': 'n1', 'text': text},
  );

  SyncRecord task(TaskItem t, DateTime updatedAt, {bool deleted = false}) => SyncRecord(
    type: RecordType.task,
    id: t.id,
    zone: zone,
    updatedAt: updatedAt,
    deleted: deleted,
    payload: deleted ? const {} : t.toJson(),
  );

  TaskItem base({String title = 'Rapor', List<SubTask> subtasks = const []}) =>
      TaskItem(id: 't1', title: title, createdAt: created, listId: 'work', subtasks: subtasks);

  TaskItem payloadTask(MergeResult r) => TaskItem.fromJson(r.record.payload);

  test('not: sonra yazılan kazanır; eşitlikte uzak; kaybeden yerel sürüm loser olur', () {
    final local = note('yerel', at(10, 0));
    final remote = note('uzak', at(10, 5));
    final r = mergeRecords(local, remote);
    expect(r.winner, MergeWinner.remote);
    expect(r.record.payload['text'], 'uzak');
    expect(r.loser, same(local));

    final newerLocal = note('yerel', at(10, 10));
    final r2 = mergeRecords(newerLocal, remote);
    expect(r2.winner, MergeWinner.local);
    expect(r2.record, same(newerLocal));
    expect(r2.loser, isNull);

    final tieLocal = note('yerel', at(10, 5));
    final r3 = mergeRecords(tieLocal, remote);
    expect(r3.winner, MergeWinner.remote);
    expect(r3.record.payload['text'], 'uzak');
    expect(r3.loser, same(tieLocal));

    // The same content on both sides loses nothing.
    final r4 = mergeRecords(note('uzak', at(10, 0)), remote);
    expect(r4.winner, MergeWinner.remote);
    expect(r4.loser, isNull);
  });

  test(
    "RF3: A tamamladı (10:00), B başlığı değiştirdi (10:05, tamam değil, reopenedAt yok) → B'nin başlığı, done true",
    () {
      final a = task(base().copyWith(done: true, completedAt: () => at(10, 0), completedBy: () => 'ayse'), at(10, 0));
      final b = task(base(title: 'Rapor v2'), at(10, 5));
      final r = mergeRecords(a, b);
      expect(r.winner, MergeWinner.merged);
      expect(r.record.updatedAt, at(10, 5).add(const Duration(milliseconds: 1)));
      final t = payloadTask(r);
      expect(t.title, 'Rapor v2');
      expect(t.done, isTrue);
      expect(t.completedAt, at(10, 0));
      expect(t.completedBy, 'ayse');
      expect(t.reopenedAt, isNull);
      // A's title is gone from the result: A's version is the loser.
      expect(r.loser, same(a));
    },
  );

  test('RF3: A tamamladı (10:00), B açıkça geri açtı (reopenedAt 10:05) → done false', () {
    final a = task(base().copyWith(done: true, completedAt: () => at(10, 0), completedBy: () => 'ayse'), at(10, 0));
    final b = task(base().copyWith(reopenedAt: () => at(10, 5)), at(10, 5));
    final r = mergeRecords(a, b);
    expect(r.winner, MergeWinner.remote);
    final t = payloadTask(r);
    expect(t.done, isFalse);
    expect(t.completedAt, isNull);
    expect(t.completedBy, isNull);
    expect(t.reopenedAt, at(10, 5));
  });

  test('RF3: geri açıldıktan sonra yeniden tamamlandı (completedAt 10:10 > reopenedAt 10:05) → done true', () {
    final a = task(base().copyWith(done: true, completedAt: () => at(10, 10), completedBy: () => 'ayse'), at(10, 10));
    final b = task(base().copyWith(reopenedAt: () => at(10, 5)), at(10, 5));
    final r = mergeRecords(b, a);
    final t = payloadTask(r);
    expect(t.done, isTrue);
    expect(t.completedAt, at(10, 10));
    expect(t.completedBy, 'ayse');
    expect(t.reopenedAt, at(10, 5));
    // A wrote last, but the result also carries B's reopenedAt.
    expect(r.winner, MergeWinner.merged);
    // B's reopen is kept and was followed by a later completion: nothing of B is lost.
    expect(r.loser, isNull);
  });

  test("RF3: A sildi (10:00), B düzenledi (10:05) → kayıt yaşar; A sildi (10:05), B düzenledi (10:00) → silinir, B'nin sürümü loser", () {
    final deletedEarly = task(base(), at(10, 0), deleted: true);
    final editedLate = task(base(title: 'Rapor v2'), at(10, 5));
    final lives = mergeRecords(deletedEarly, editedLate);
    expect(lives.record.deleted, isFalse);
    expect(payloadTask(lives).title, 'Rapor v2');
    expect(lives.winner, MergeWinner.remote);
    expect(lives.loser, isNull, reason: 'a tombstone has no content to lose');

    final editedEarly = task(base(title: 'Rapor v2'), at(10, 0));
    final deletedLate = task(base(), at(10, 5), deleted: true);
    final gone = mergeRecords(editedEarly, deletedLate);
    expect(gone.record.deleted, isTrue);
    expect(gone.winner, MergeWinner.remote);
    expect(gone.loser, same(editedEarly));
  });

  test(
    'RF1: aynı hazır liste: yerel pristineTime, uzak adı değişmiş → uzak kazanır, loser yok (kaybolan içerik yok)',
    () {
      final local = SyncRecord(
        type: RecordType.list,
        id: 'work',
        zone: const ZoneRef.private('list-work'),
        updatedAt: RecordIndex.pristineTime,
        payload: const {'id': 'work', 'name': 'İş'},
      );
      final remote = SyncRecord(
        type: RecordType.list,
        id: 'work',
        zone: const ZoneRef.private('list-work'),
        updatedAt: at(9, 0),
        payload: const {'id': 'work', 'name': 'Ofis'},
      );
      final r = mergeRecords(local, remote);
      expect(r.winner, MergeWinner.remote);
      expect(r.record.payload['name'], 'Ofis');
      expect(r.loser, isNull);
    },
  );

  test('alt görevler: iki tarafta farklı eklenenler birleşir; birinde tamam olan tamam; kazananın sırası korunur', () {
    const s1 = SubTask(id: 's1', title: 'Bir');
    const s2 = SubTask(id: 's2', title: 'İki');
    final local = task(
      base(
        subtasks: [
          s1.copyWith(done: true),
          s2,
          const SubTask(id: 'l1', title: 'Yerel'),
        ],
      ),
      at(10, 0),
    );
    final remote = task(
      base(
        subtasks: [
          s2,
          s1,
          const SubTask(id: 'r1', title: 'Uzak'),
        ],
      ),
      at(10, 5),
    );
    final r = mergeRecords(local, remote);
    expect(r.winner, MergeWinner.merged);
    final subs = payloadTask(r).subtasks;
    expect(subs.map((s) => s.id), ['s2', 's1', 'r1', 'l1']);
    expect(subs.firstWhere((s) => s.id == 's1').done, isTrue);
    expect(subs.firstWhere((s) => s.id == 's2').done, isFalse);
    expect(r.record.updatedAt, at(10, 5).add(const Duration(milliseconds: 1)));
    // Every local subtask (and its completion) survives; order is not content.
    expect(r.loser, isNull);
  });

  test('yerel yalnız tamamladı, uzak yalnız alt görev ekledi → birleşimde yerelden kayıp yok, loser yok', () {
    final local = task(base().copyWith(done: true, completedAt: () => at(10, 0), completedBy: () => 'ayse'), at(10, 0));
    final remote = task(
      base(
        subtasks: const [SubTask(id: 'r1', title: 'Uzak')],
      ),
      at(10, 5),
    );
    final r = mergeRecords(local, remote);
    expect(r.winner, MergeWinner.merged);
    final t = payloadTask(r);
    expect(t.done, isTrue);
    expect(t.subtasks.map((s) => s.id), ['r1']);
    expect(r.loser, isNull);

    // A second device holding the same local version receives the merged record.
    final r2 = mergeRecords(local, r.record);
    expect(r2.winner, MergeWinner.remote);
    expect(r2.loser, isNull);
  });

  test('yerel alt görevin başlığı ya da tamamı sonuçta yoksa loser yereldir', () {
    final local = task(
      base(
        subtasks: const [SubTask(id: 's1', title: 'Yerel başlık', done: true)],
      ),
      at(10, 0),
    );
    final renamed = task(
      base(
        subtasks: const [SubTask(id: 's1', title: 'Uzak başlık')],
      ),
      at(10, 5),
    );
    expect(mergeRecords(local, renamed).loser, same(local));
  });

  test("birleşim simetrik: mergeRecords(a, b) ile mergeRecords(b, a) aynı payload'u verir", () {
    final a = task(
      base(
        subtasks: [
          const SubTask(id: 's1', title: 'Bir', done: true),
          const SubTask(id: 'a1', title: 'A'),
        ],
      ).copyWith(done: true, completedAt: () => at(10, 0), completedBy: () => 'ayse'),
      at(10, 0),
    );
    final b = task(
      base(
        title: 'Rapor v2',
        subtasks: [
          const SubTask(id: 'b1', title: 'B'),
          const SubTask(id: 's1', title: 'Bir'),
        ],
      ).copyWith(reopenedAt: () => at(9, 0)),
      at(10, 5),
    );
    final ab = mergeRecords(a, b);
    final ba = mergeRecords(b, a);
    expect(ab.record.payload, ba.record.payload);
    expect(ab.record.updatedAt, ba.record.updatedAt);
    expect(ab.record.deleted, ba.record.deleted);
    expect(ab.winner, MergeWinner.merged);
    expect(ba.winner, MergeWinner.merged);
  });

  test('aynı kaydın iki eş sürümü değişmeden kalır', () {
    final a = task(base(), at(10, 0));
    final r = mergeRecords(a, task(base(), at(10, 0)));
    expect(r.winner, MergeWinner.remote);
    expect(r.loser, isNull);
    expect(r.record.updatedAt, at(10, 0));
  });

  test('okunamayan görev yükü kayıt düzeyinde çözülür', () {
    final local = SyncRecord(
      type: RecordType.task,
      id: 't1',
      zone: zone,
      updatedAt: at(10, 0),
      payload: const {'bad': 1},
    );
    final remote = task(base(), at(10, 5));
    final r = mergeRecords(local, remote);
    expect(r.winner, MergeWinner.remote);
    expect(r.record, same(remote));
    expect(r.loser, same(local));
  });
}
