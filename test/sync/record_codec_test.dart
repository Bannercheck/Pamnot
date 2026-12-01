import 'dart:convert';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:pamnot/features/meetings/meeting.dart';
import 'package:pamnot/features/sync/record_codec.dart';
import 'package:pamnot/features/sync/record_index.dart';
import 'package:pamnot/features/sync/snapshot.dart';
import 'package:pamnot/features/sync/zone_ref.dart';
import 'package:pamnot/models/habit.dart';
import 'package:pamnot/models/note.dart';
import 'package:pamnot/models/reminder.dart';
import 'package:pamnot/models/task.dart';
import 'package:pamnot/models/task_list.dart';

final now = DateTime.utc(2026, 11, 27, 14);
final created = DateTime(2026, 11, 20, 9, 30);

IndexEntry entryFor(ZoneRef zone, {DateTime? at, bool deleted = false}) =>
    IndexEntry(fp: 'x', updatedAt: at ?? DateTime.utc(2026, 11, 27, 13), zone: zone, deleted: deleted);

Map<String, Object?> wireOf(RecordType type, String id, Map<String, Object?> json, ZoneRef zone, {DateTime? at}) =>
    encodeRecord(type, id, SnapshotItem(json, zone), entryFor(zone, at: at)).toWire();

TaskItem task(String id, {String listId = 'work', String title = 'Rapor', String notes = '', int subtasks = 0}) =>
    TaskItem(
      id: id,
      title: title,
      notes: notes,
      createdAt: created,
      listId: listId,
      due: DateTime(2026, 12, 1, 10),
      hasTime: true,
      subtasks: [for (var i = 0; i < subtasks; i++) SubTask(id: 's$i', title: 'a')],
    );

Map<String, Object?> taskWire(TaskItem t) => wireOf(RecordType.task, t.id, t.toJson(), ZoneRef.forList(t.listId));

/// A wire map whose payload is [payload] as given.
Map<String, Object?> raw(String type, String id, String zone, Object? payload, {int? updatedAt, bool deleted = false}) => {
      'type': type,
      'id': id,
      'zone': zone,
      'updatedAt': updatedAt ?? DateTime.utc(2026, 11, 27, 13).millisecondsSinceEpoch,
      'deleted': deleted,
      'payload': payload,
    };

void expectRejected(Decoded d, String code) {
  expect(d.records, isEmpty);
  expect(d.rejected, hasLength(1));
  expect(d.rejected.single.code, code);
}

void main() {
  test('altı tür için encode → toWire → decodeBatch → toModels gidiş dönüşü aynı modeli verir', () {
    const list = TaskList(id: 'work', name: 'İş', colorIndex: 2, icon: 'work', order: 1, builtIn: true);
    final t = task('t1');
    final note = Note(id: 'n1', title: 'Fikir', body: 'gövde', tags: const ['a'], createdAt: created, updatedAt: created);
    final rem = Reminder(id: 'r1', title: 'İlaç', note: 'not', at: DateTime(2026, 12, 2, 8), createdAt: created);
    final habit = Habit(id: 'h1', name: 'Yürüyüş', checkins: const {'2026-11-26'}, createdAt: created);
    final meeting = Meeting(
      id: 'm1',
      title: 'Toplantı',
      startedAt: created,
      duration: const Duration(minutes: 30),
      locale: 'tr-TR',
      segments: const [MeetingSegment(start: Duration(seconds: 3), text: 'merhaba')],
      updatedAt: created,
    );
    final at = DateTime.utc(2026, 11, 27, 12, 0, 0, 250);
    final wires = [
      wireOf(RecordType.list, 'work', list.toJson(), ZoneRef.forList('work'), at: at),
      wireOf(RecordType.task, 't1', t.toJson(), ZoneRef.forList('work'), at: at),
      wireOf(RecordType.note, 'n1', note.toJson(), ZoneRef.personal, at: at),
      wireOf(RecordType.reminder, 'r1', rem.toJson(), ZoneRef.personal, at: at),
      wireOf(RecordType.habit, 'h1', habit.toJson(), ZoneRef.personal, at: at),
      wireOf(RecordType.meeting, 'm1', meeting.toJson(), ZoneRef.personal, at: at),
    ];
    final d = decodeBatch(wires, now);
    expect(d.rejected, isEmpty);
    expect(d.records, hasLength(6));
    expect(d.records.every((r) => r.updatedAt == at), isTrue);
    final m = toModels(d.records);
    expect(m.lists.single.toJson(), list.toJson());
    expect(m.tasks.single.toJson(), t.toJson());
    expect(m.notes.single.toJson(), note.toJson());
    expect(m.reminders.single.toJson(), rem.toJson());
    expect(m.habits.single.toJson(), habit.toJson());
    expect(m.meetings.single.toJson(), meeting.toJson());
  });

  test('paylaşılan listedeki görev tele çıplak liste kimliğiyle çıkar; dönüşte shared:<sahip>:<id> olur', () {
    final t = task('t2', listId: 'shared:_own1:shop');
    final rec = encodeRecord(RecordType.task, 't2', SnapshotItem(t.toJson(), ZoneRef.forList(t.listId)),
        entryFor(ZoneRef.forList(t.listId)));
    expect(rec.payload['list'], 'shop');
    expect(rec.zone, const ZoneRef.shared('_own1', 'list-shop'));
    final wire = rec.toWire();
    expect(wire['payload'] as String, isNot(contains('shared:')));

    const list = TaskList(id: 'shared:_own1:shop', name: 'Market');
    final lrec = encodeRecord(RecordType.list, list.id, SnapshotItem(list.toJson(), ZoneRef.forList(list.id)),
        entryFor(ZoneRef.forList(list.id)));
    expect(lrec.id, 'shop');
    expect(lrec.toWire()['payload'] as String, isNot(contains('shared:')));

    final d = decodeBatch([wire, lrec.toWire()], now);
    expect(d.rejected, isEmpty);
    final m = toModels(d.records);
    expect(m.tasks.single.listId, 'shared:_own1:shop');
    expect(m.lists.single.id, 'shared:_own1:shop');
    expect(d.records.map((r) => r.key), containsAll(['task:t2', 'list:shared:_own1:shop']));
  });

  test('RF2: 501 karakter başlık, 100 001 karakter not, 201 alt görev → limit ile reddedilir; 500 / 100 000 / 200 kabul',
      () {
    expectRejected(decodeBatch([taskWire(task('a', title: 'x' * 501))], now), 'limit');
    expectRejected(decodeBatch([taskWire(task('a', notes: 'x' * 100001))], now), 'limit');
    expectRejected(decodeBatch([taskWire(task('a', subtasks: 201))], now), 'limit');
    final n = Note(id: 'n', body: 'x' * 100001, createdAt: created, updatedAt: created);
    expectRejected(decodeBatch([wireOf(RecordType.note, 'n', n.toJson(), ZoneRef.personal)], now), 'limit');

    final ok = decodeBatch([
      taskWire(task('a', title: 'x' * 500)),
      taskWire(task('b', notes: 'x' * 100000)),
      taskWire(task('c', subtasks: 200)),
      wireOf(RecordType.note, 'n',
          Note(id: 'n', body: 'x' * 100000, createdAt: created, updatedAt: created).toJson(), ZoneRef.personal),
    ], now);
    expect(ok.rejected, isEmpty);
    expect(ok.records, hasLength(4));
    expect(toModels(ok.records).tasks.firstWhere((t) => t.id == 'c').subtasks, hasLength(200));
  });

  test('RF2: 2200 yılı vade ve 1999 createdAt → date ile reddedilir', () {
    final far = task('a').copyWith(due: () => DateTime(2200));
    expectRejected(decodeBatch([taskWire(far)], now), 'date');
    final old = TaskItem(id: 'b', title: 'x', createdAt: DateTime(1999, 6), listId: 'work');
    expectRejected(decodeBatch([taskWire(old)], now), 'date');
    // The envelope's own time is checked too.
    final w = taskWire(task('c'))..['updatedAt'] = DateTime.utc(1999).millisecondsSinceEpoch;
    expectRejected(decodeBatch([w], now), 'date');
  });

  test('RF2: updatedAt şimdiden 1 gün ileride → kayıt kabul edilir, updatedAt now olur', () {
    final w = taskWire(task('a'))..['updatedAt'] = now.add(const Duration(days: 1)).millisecondsSinceEpoch;
    final d = decodeBatch([w], now);
    expect(d.rejected, isEmpty);
    expect(d.records.single.updatedAt, now);
    // Within the skew it stays as sent.
    final near = now.add(const Duration(minutes: 4));
    final w2 = taskWire(task('b'))..['updatedAt'] = near.millisecondsSinceEpoch;
    expect(decodeBatch([w2], now).records.single.updatedAt, near);
  });

  test('RF2: bilinmeyen tür, boş kimlik, "../x" kimliği, payload JSON değil, payload dizi → reddedilir', () {
    final good = jsonEncode(task('a').toJson());
    expectRejected(decodeBatch([raw('photo', 'a', 'list-work', good)], now), 'type');
    expectRejected(decodeBatch([raw('task', '', 'list-work', good)], now), 'id');
    expectRejected(decodeBatch([raw('task', '../x', 'list-work', good)], now), 'id');
    expectRejected(decodeBatch([raw('task', 'a' * 129, 'list-work', good)], now), 'id');
    expectRejected(decodeBatch([raw('task', 'a', 'list-../x', good)], now), 'zone');
    expectRejected(decodeBatch([raw('task', 'a', 'list-work', '{not json')], now), 'payload');
    expectRejected(decodeBatch([raw('task', 'a', 'list-work', '[1,2]')], now), 'payload');
    expectRejected(decodeBatch([raw('task', 'a', 'list-work', 42)], now), 'payload');
    expectRejected(decodeBatch([raw('task', 'a', 'list-work', 'x' * 1000001)], now), 'limit');
    expectRejected(decodeBatch([raw('task', 'a', 'list-work', jsonEncode({'title': 3, 'createdAt': '2026-11-20'}))], now),
        'model');
    expectRejected(decodeBatch([raw('note', 'a', 'personal', jsonEncode({'tags': [1], 'createdAt': '2026-11-20', 'updatedAt': '2026-11-20'}))], now),
        'model');
    final noTime = raw('task', 'a', 'list-work', good)..remove('updatedAt');
    expectRejected(decodeBatch([noTime], now), 'date');
  });

  test('RF2: paylaşılan bölgeden gelen görev payload\'da "list":"work" dese de bölgenin listesine yazılır', () {
    final payload = jsonEncode(task('a').toJson()..['list'] = 'work');
    final d = decodeBatch([raw('task', 'a', 'shared:_own1:list-shop', payload)], now);
    expect(d.rejected, isEmpty);
    expect(toModels(d.records).tasks.single.listId, 'shared:_own1:shop');
    final p = decodeBatch([raw('task', 'a', 'list-home', payload)], now);
    expect(toModels(p.records).tasks.single.listId, 'home');
  });

  test('RF2: paylaşılan bölgede not ya da toplantı kaydı → zone ile reddedilir; liste kimliği bölgeyle uyuşmuyorsa reddedilir',
      () {
    final note = jsonEncode(Note(id: 'n', createdAt: created, updatedAt: created).toJson());
    expectRejected(decodeBatch([raw('note', 'n', 'shared:_own1:list-shop', note)], now), 'zone');
    expectRejected(decodeBatch([raw('meeting', 'm', 'shared:_own1:list-shop', '{}')], now), 'zone');
    expectRejected(decodeBatch([raw('note', 'n', 'list-work', note)], now), 'zone');
    final t = jsonEncode(task('a').toJson());
    expectRejected(decodeBatch([raw('task', 'a', 'personal', t)], now), 'zone');
    final l = jsonEncode(const TaskList(id: 'work', name: 'İş').toJson());
    expectRejected(decodeBatch([raw('list', 'work', 'list-home', l)], now), 'zone');
    expectRejected(decodeBatch([raw('list', 'work', 'shared:_own1:list-shop', l)], now), 'zone');
    expect(decodeBatch([raw('list', 'shop', 'shared:_own1:list-shop', l)], now).rejected, isEmpty);
  });

  test('RF2: bir bozuk kayıt diğer 199 kaydın kabulünü engellemez; rejected yalnız anahtar ve kod taşır', () {
    final wires = [for (var i = 0; i < 199; i++) taskWire(task('t$i'))];
    wires.insert(57, taskWire(task('bad', title: 'gizli ${'x' * 600}')));
    wires.insert(0, raw('task', 'a/b', 'list-work', 'gizli metin'));
    final d = decodeBatch(wires, now);
    expect(d.records, hasLength(199));
    expect(d.rejected, hasLength(2));
    expect(d.rejected.map((r) => r.code), ['id', 'limit']);
    expect(d.rejected[1].key, 'task:bad');
    for (final r in d.rejected) {
      expect(r.key, isNot(contains('gizli')));
      expect(r.key, isNot(contains('/')));
    }
  });

  test('silinmiş kayıt payload olmadan kabul edilir', () {
    final w = raw('meeting', 'm1', 'personal', null, deleted: true)..remove('payload');
    final d = decodeBatch([w], now);
    expect(d.rejected, isEmpty);
    expect(d.records.single.deleted, isTrue);
    expect(d.records.single.key, 'meeting:m1');
    expect(toModels(d.records).meetings, isEmpty);

    final ts = tombstoneRecord(RecordType.list, 'shared:_own1:shop', entryFor(ZoneRef.forList('shared:_own1:shop')));
    expect(ts.deleted, isTrue);
    expect(ts.id, 'shop');
    final back = decodeBatch([ts.toWire()], now);
    expect(back.records.single.key, 'list:shared:_own1:shop');
  });

  test('decodeBatch Isolate.run içinde çalışır (üst düzey işlev, kapanış yakalamaz)', () async {
    final wires = [taskWire(task('a')), raw('photo', 'b', 'personal', '{}')];
    final d = await Isolate.run(() => decodeBatch(wires, now));
    expect(d.records.single.key, 'task:a');
    expect(d.rejected.single.code, 'type');
    expect(toModels(d.records).tasks.single.title, 'Rapor');
  });
}
