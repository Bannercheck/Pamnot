import 'dart:convert';

// fake_async comes with flutter_test; pubspec.yaml is not this task's file.
// ignore: depend_on_referenced_packages
import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pamnot/data/store.dart';
import 'package:pamnot/features/meetings/meeting.dart';
import 'package:pamnot/features/meetings/meetings_controller.dart';

/// Counts writes to the meetings document and can be told to fail them.
class _CountingStore extends MemoryStore {
  _CountingStore();

  int writes = 0;
  bool failing = false;

  @override
  Future<void> write(String key, String value) async {
    if (failing) throw StateError('disk full');
    if (key == MeetingsController.storeKey) writes++;
    await super.write(key, value);
  }
}

void main() {
  var clock = DateTime.utc(2026, 11, 27, 14);
  DateTime now() => clock;
  var ids = 0;
  String newId() => 'm${++ids}';

  setUp(() {
    clock = DateTime.utc(2026, 11, 27, 14);
    ids = 0;
  });

  MeetingsController make(KeyValueStore store) => MeetingsController(store: store, now: now, newId: newId);

  List<Map<String, Object?>> items(MemoryStore store) {
    final doc = jsonDecode(store.data[MeetingsController.storeKey]!) as Map<String, Object?>;
    expect(doc['v'], 1);
    return (doc['items']! as List).cast<Map<String, Object?>>();
  }

  Meeting meeting(
    String id, {
    String title = 'T',
    bool open = false,
    List<MeetingSegment> segments = const [],
    DateTime? startedAt,
  }) => Meeting(
    id: id,
    title: title,
    startedAt: startedAt ?? DateTime.utc(2026, 11, 20, 10),
    duration: const Duration(minutes: 5),
    locale: 'tr-TR',
    segments: segments,
    updatedAt: DateTime.utc(2026, 11, 20, 11),
    open: open,
  );

  String doc(List<Object?> list) => jsonEncode({'v': 1, 'items': list});

  test('begin + appendSegment her paragrafta belgeyi yazar (yazma sayısı paragraf sayısı + 1)', () async {
    final store = _CountingStore();
    final c = make(store);
    await c.load();
    final m = c.begin(title: 'Haftalık', locale: 'tr-TR');
    expect(m.open, isTrue);
    expect(c.meetings.single.id, m.id);
    await Future<void>.delayed(Duration.zero);
    expect(store.writes, 1);
    expect(items(store).single['open'], true);

    await c.appendSegment(m.id, const MeetingSegment(start: Duration.zero, text: 'Merhaba.'));
    expect(store.writes, 2);
    await c.appendSegment(m.id, const MeetingSegment(start: Duration(seconds: 40), text: 'Bütçe.'));
    expect(store.writes, 3);
    expect([for (final s in items(store).single['segments']! as List) (s as Map)['text']], ['Merhaba.', 'Bütçe.']);

    await c.finish(m.id, const Duration(minutes: 3));
    expect(c.byId(m.id)!.open, isFalse);
    expect(c.byId(m.id)!.duration, const Duration(minutes: 3));
    await c.flush();
    expect(items(store).single.containsKey('open'), isFalse);
    c.dispose();
  });

  test(
    'RF4: open kalan toplantı load\'da kapanır, paragrafları kalır, duration son paragrafın başlangıcıdır',
    () async {
      final store = MemoryStore({
        MeetingsController.storeKey: doc([
          meeting(
            'a',
            open: true,
            segments: const [
              MeetingSegment(start: Duration.zero, text: 'Bir.'),
              MeetingSegment(start: Duration(minutes: 7), text: 'İki.'),
            ],
          ).toJson(),
        ]),
      });
      final c = make(store);
      await c.load();
      final m = c.byId('a')!;
      expect(m.open, isFalse);
      expect(m.segments.length, 2);
      expect(m.duration, const Duration(minutes: 7));
      await c.flush();
      expect(items(store).single.containsKey('open'), isFalse);
      c.dispose();
    },
  );

  test('RF4: paragrafsız open toplantı load\'da silinir', () async {
    final store = MemoryStore({
      MeetingsController.storeKey: doc([meeting('a', open: true).toJson(), meeting('b').toJson()]),
    });
    final c = make(store);
    await c.load();
    expect(c.byId('a'), isNull);
    expect([for (final m in c.meetings) m.id], ['b']);
    await c.flush();
    expect([for (final j in items(store)) j['id']], ['b']);
    c.dispose();
  });

  test('RF4: yazma hatasında istisna yok; store düzelince paragraf diskte', () {
    final print = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {};
    addTearDown(() => debugPrint = print);
    fakeAsync((async) {
      final store = _CountingStore()..failing = true;
      final c = make(store);
      final m = c.begin(title: 'T', locale: 'tr-TR');
      Object? error;
      c
          .appendSegment(m.id, const MeetingSegment(start: Duration.zero, text: 'Kaybolmasın.'))
          .catchError((Object e) => error = e);
      async.flushMicrotasks();
      expect(error, isNull);
      expect(store.data.containsKey(MeetingsController.storeKey), isFalse);

      store.failing = false;
      async.elapse(const Duration(seconds: 3));
      expect([for (final s in items(store).single['segments']! as List) (s as Map)['text']], ['Kaybolmasın.']);
      c.dispose();
    });
  });

  test('search: "ISTANBUL" "İstanbul" geçen toplantıyı bulur; boş sorgu hepsini döner', () async {
    final store = MemoryStore({
      MeetingsController.storeKey: doc([
        meeting(
          'a',
          title: 'Bütçe',
          segments: const [MeetingSegment(start: Duration.zero, text: 'İstanbul ofisi açılıyor.')],
        ).toJson(),
        meeting('b', title: 'Görüşme', startedAt: DateTime.utc(2026, 11, 21)).toJson(),
      ]),
    });
    final c = make(store);
    await c.load();
    expect([for (final m in c.search('ISTANBUL')) m.id], ['a']);
    expect([for (final m in c.search('istanbul')) m.id], ['a']);
    expect([for (final m in c.search('GÖRÜŞME')) m.id], ['b']);
    expect([for (final m in c.search('gorusme')) m.id], ['b']);
    expect([for (final m in c.search('')) m.id], ['b', 'a']);
    expect([for (final m in c.search('  ')) m.id], ['b', 'a']);
    expect(c.search('Ankara'), isEmpty);
    c.dispose();
  });

  test('delete / restore; markAdded aynı kimliği iki kez eklemez', () async {
    final store = MemoryStore({
      MeetingsController.storeKey: doc([
        meeting('a').toJson(),
        meeting('b', startedAt: DateTime.utc(2026, 11, 21)).toJson(),
      ]),
    });
    final c = make(store);
    await c.load();
    var notified = 0;
    c.addListener(() => notified++);

    c.markAdded('a', 't1');
    c.markAdded('a', 't1');
    c.markAdded('a', 't2');
    expect(c.byId('a')!.addedTaskIds, ['t1', 't2']);

    c.rename('a', 'Yeni ad');
    expect(c.byId('a')!.title, 'Yeni ad');

    final removed = c.delete('a')!;
    expect(c.byId('a'), isNull);
    expect(c.delete('a'), isNull);
    c.restore(removed);
    expect([for (final m in c.meetings) m.id], ['b', 'a']);
    expect(c.byId('a')!.title, 'Yeni ad');
    expect(notified, greaterThanOrEqualTo(4));

    await c.flush();
    expect([for (final j in items(store)) j['id']], ['b', 'a']);
    expect(items(store).last['addedTaskIds'], ['t1', 't2']);
    c.dispose();
  });

  test('applyRemote tek bildirimle upsert ve silme uygular; flush yazar', () async {
    final store = MemoryStore({
      MeetingsController.storeKey: doc([
        meeting('a').toJson(),
        meeting('b', startedAt: DateTime.utc(2026, 11, 21)).toJson(),
      ]),
    });
    final c = make(store);
    await c.load();
    var notified = 0;
    c.addListener(() => notified++);

    c.applyRemote([meeting('a', title: 'Uzaktan'), meeting('c', startedAt: DateTime.utc(2026, 11, 22))], {'b'});
    expect(notified, 1);
    expect([for (final m in c.meetings) m.id], ['c', 'a']);
    expect(c.byId('a')!.title, 'Uzaktan');

    await c.flush();
    expect([for (final j in items(store)) j['id']], ['c', 'a']);
    c.dispose();
  });

  test('bozuk meetings belgesi boş liste demektir', () async {
    for (final raw in [
      '{bozuk',
      '[]',
      jsonEncode({'v': 1, 'items': 'x'}),
      jsonEncode({'v': 1}),
    ]) {
      final c = make(MemoryStore({MeetingsController.storeKey: raw}));
      await c.load();
      expect(c.meetings, isEmpty, reason: raw);
      c.dispose();
    }

    // A bad item is skipped; the good ones stay.
    final c = make(
      MemoryStore({
        MeetingsController.storeKey: doc([
          {'id': 'x'},
          42,
          meeting('a').toJson(),
        ]),
      }),
    );
    await c.load();
    expect([for (final m in c.meetings) m.id], ['a']);
    c.dispose();
  });
}
