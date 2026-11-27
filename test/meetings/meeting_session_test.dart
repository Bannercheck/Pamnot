import 'dart:convert';

// fake_async comes with flutter_test; pubspec.yaml is not this task's file.
// ignore: depend_on_referenced_packages
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:pamnot/data/store.dart';
import 'package:pamnot/features/meetings/meeting.dart';
import 'package:pamnot/features/meetings/meeting_engine.dart';
import 'package:pamnot/features/meetings/meeting_session.dart';
import 'package:pamnot/features/meetings/meetings_controller.dart';
import 'package:pamnot/l10n/strings.dart';

import '../support/fake_meeting_engine.dart';

/// Counts the flushes the session asks for itself, apart from the writes
/// [begin], [appendSegment] and [finish] make on their own.
class _CountingMeetings extends MeetingsController {
  _CountingMeetings({required super.store, required super.now}) : super(newId: () => 'm1');

  int checkpointFlushes = 0;
  int begins = 0;
  bool _inner = false;

  @override
  Meeting begin({required String title, required String locale}) {
    begins++;
    _inner = true;
    try {
      return super.begin(title: title, locale: locale);
    } finally {
      _inner = false;
    }
  }

  @override
  Future<void> appendSegment(String id, MeetingSegment s) {
    _inner = true;
    try {
      return super.appendSegment(id, s);
    } finally {
      _inner = false;
    }
  }

  @override
  Future<void> finish(String id, Duration duration) {
    _inner = true;
    try {
      return super.finish(id, duration);
    } finally {
      _inner = false;
    }
  }

  @override
  Future<void> flush() {
    if (!_inner) checkpointFlushes++;
    return super.flush();
  }
}

void main() {
  setUpAll(() => initializeDateFormatting());

  final base = DateTime(2026, 11, 27, 14);

  late FakeMeetingEngine engine;
  late MemoryStore store;
  late _CountingMeetings meetings;
  late MeetingSession session;

  /// Builds the session on [async]'s clock.
  void make(FakeAsync async, {MeetingAvailability availability = MeetingAvailability.ready}) {
    DateTime now() => base.add(async.elapsed);
    engine = FakeMeetingEngine(availabilityValue: availability);
    store = MemoryStore();
    meetings = _CountingMeetings(store: store, now: now);
    session = MeetingSession(engine: engine, meetings: meetings, strings: S.tr, now: now);
  }

  /// The stored meetings document's items.
  List<Map<String, Object?>> stored() {
    final raw = store.data[MeetingsController.storeKey];
    if (raw == null) return const [];
    return ((jsonDecode(raw) as Map)['items'] as List).cast<Map<String, Object?>>();
  }

  /// Starts listening and hears the first event.
  void listen(FakeAsync async) {
    session.prepare();
    async.flushMicrotasks();
    session.start('tr-TR');
    async.flushMicrotasks();
    engine.emit(const MeetingPartial('Merhaba'));
    async.flushMicrotasks();
  }

  test('start → preparing → listening; begin bir kez çağrılır; iki final iki paragraf olarak diskte', () {
    fakeAsync((async) {
      make(async);
      session.prepare();
      async.flushMicrotasks();
      expect(session.availability, MeetingAvailability.ready);
      expect(session.phase, MeetingPhase.idle);
      session.start('tr-TR');
      async.flushMicrotasks();
      expect(session.phase, MeetingPhase.preparing);
      expect(engine.startLocales, ['tr-TR']);
      engine.emit(const MeetingPartial('Bir'));
      async.flushMicrotasks();
      expect(session.phase, MeetingPhase.listening);
      expect(session.partial, 'Bir');
      expect(meetings.begins, 1);
      expect(session.meetingId, 'm1');
      engine.emit(const MeetingFinal(text: 'Birinci', start: Duration.zero));
      async.flushMicrotasks();
      expect(session.partial, '');
      engine.emit(const MeetingFinal(text: 'İkinci', start: Duration(seconds: 5)));
      async.flushMicrotasks();
      expect(meetings.begins, 1);
      final items = stored();
      expect(items, hasLength(1));
      expect(items.single['title'], defaultMeetingTitle(S.tr, base));
      expect([for (final s in items.single['segments']! as List) (s as Map)['text']], ['Birinci', 'İkinci']);
      session.start('tr-TR');
      async.flushMicrotasks();
      expect(engine.starts, 1);
      session.dispose();
    });
  });

  test('RF4: kesinti gelince interrupted; 10 dk beklense de engine.resumes == 0; resume sonrası dinleme sürer ve önceki metin durur', () {
    fakeAsync((async) {
      make(async);
      listen(async);
      engine.emit(const MeetingFinal(text: 'Önce', start: Duration.zero));
      async.elapse(const Duration(minutes: 1));
      engine.emit(const MeetingInterrupted());
      async.flushMicrotasks();
      expect(session.phase, MeetingPhase.interrupted);
      async.elapse(const Duration(minutes: 10));
      expect(engine.resumes, 0);
      expect(session.phase, MeetingPhase.interrupted);
      expect(session.elapsed, const Duration(minutes: 1));
      session.resume();
      async.flushMicrotasks();
      expect(engine.resumes, 1);
      expect(session.phase, MeetingPhase.listening);
      engine.emit(const MeetingFinal(text: 'Sonra', start: Duration(minutes: 1)));
      async.elapse(const Duration(minutes: 1));
      expect(session.elapsed, const Duration(minutes: 2));
      expect(meetings.byId('m1')!.segments.map((s) => s.text), ['Önce', 'Sonra']);
      session.dispose();
    });
  });

  test('RF4: hata gelince failed, metin kalır, toplantı kapanır, engine.starts == 1 kalır', () {
    fakeAsync((async) {
      make(async);
      listen(async);
      engine.emit(const MeetingFinal(text: 'Kalır', start: Duration.zero));
      async.elapse(const Duration(minutes: 3));
      engine.emit(const MeetingError('failed'));
      async.elapse(const Duration(minutes: 5));
      expect(session.phase, MeetingPhase.failed);
      expect(session.errorCode, 'failed');
      expect(engine.starts, 1);
      final m = meetings.byId('m1')!;
      expect(m.open, isFalse);
      expect(m.duration, const Duration(minutes: 3));
      expect(m.transcript, 'Kalır');
      expect(stored().single['open'], isNot(true));
      session.dispose();
    });
  });

  test('RF4: mic_denied: toplantı kaydı oluşmaz ya da boş kayıt silinir', () {
    fakeAsync((async) {
      // Denied before anything was heard: no record at all.
      make(async);
      session.prepare();
      async.flushMicrotasks();
      session.start('tr-TR');
      async.flushMicrotasks();
      engine.emit(const MeetingError('mic_denied'));
      async.elapse(const Duration(seconds: 1));
      expect(session.phase, MeetingPhase.failed);
      expect(session.errorCode, 'mic_denied');
      expect(meetings.meetings, isEmpty);
      expect(stored(), isEmpty);
      session.dispose();

      // Denied after an early event opened a record: the empty record goes.
      make(async);
      session.prepare();
      async.flushMicrotasks();
      session.start('tr-TR');
      async.flushMicrotasks();
      engine.emit(const MeetingBattery(0.9));
      async.flushMicrotasks();
      expect(meetings.begins, 1);
      engine.emit(const MeetingError('mic_denied'));
      async.elapse(const Duration(seconds: 1));
      expect(session.phase, MeetingPhase.failed);
      expect(meetings.meetings, isEmpty);
      expect(stored(), isEmpty);
      session.dispose();
    });
  });

  test('RF4: 2 saat boyunca dakikada bir final: 120 paragraf, elapsed 2 saat, checkpoint 4 kez flush', () {
    fakeAsync((async) {
      make(async);
      listen(async);
      for (var i = 0; i < 120; i++) {
        engine.emit(
          MeetingFinal(
            text: 'Paragraf $i',
            start: Duration(minutes: i),
          ),
        );
        async.elapse(const Duration(minutes: 1));
      }
      expect(session.phase, MeetingPhase.listening);
      expect(session.elapsed, const Duration(hours: 2));
      expect(meetings.checkpointFlushes, 4);
      expect((stored().single['segments']! as List), hasLength(120));
      session.dispose();
    });
  });

  test('RF4: limit (4 saat) dolunca kendiliğinden biter, errorCode too_long', () {
    fakeAsync((async) {
      make(async);
      listen(async);
      engine.emit(const MeetingFinal(text: 'Uzun', start: Duration.zero));
      async.elapse(const Duration(hours: 4, seconds: 2));
      expect(session.phase, MeetingPhase.finished);
      expect(session.errorCode, 'too_long');
      expect(engine.stops, 1);
      final m = meetings.byId('m1')!;
      expect(m.open, isFalse);
      expect(m.duration, const Duration(hours: 4));
      session.dispose();
    });
  });

  test("duraklatılan süre elapsed'e sayılmaz", () {
    fakeAsync((async) {
      make(async);
      listen(async);
      async.elapse(const Duration(minutes: 5));
      session.pause();
      async.flushMicrotasks();
      expect(engine.pauses, 1);
      expect(session.phase, MeetingPhase.paused);
      async.elapse(const Duration(minutes: 20));
      expect(session.elapsed, const Duration(minutes: 5));
      session.resume();
      async.flushMicrotasks();
      async.elapse(const Duration(minutes: 2));
      expect(session.elapsed, const Duration(minutes: 7));
      session.dispose();
    });
  });

  test('pil 0,15 → batteryLow true; 0,25 → false', () {
    fakeAsync((async) {
      make(async);
      listen(async);
      expect(session.batteryLow, isFalse);
      engine.emit(const MeetingBattery(0.15));
      async.flushMicrotasks();
      expect(session.batteryLow, isTrue);
      engine.emit(const MeetingBattery(0.25));
      async.flushMicrotasks();
      expect(session.batteryLow, isFalse);
      engine.emit(const MeetingLevel(0.4));
      async.flushMicrotasks();
      expect(session.level, 0.4);
      session.dispose();
    });
  });

  test('finish: kalan partial son paragraf olur; hiç paragraf yoksa null döner ve kayıt kalmaz', () {
    fakeAsync((async) {
      make(async);
      listen(async);
      engine.emit(const MeetingFinal(text: 'Bir', start: Duration.zero));
      async.elapse(const Duration(minutes: 2));
      engine.emit(const MeetingPartial('Yarım kalan'));
      Meeting? result;
      session.finish().then((m) => result = m);
      async.flushMicrotasks();
      expect(engine.stops, 1);
      expect(session.phase, MeetingPhase.finished);
      expect(result!.segments.map((s) => s.text), ['Bir', 'Yarım kalan']);
      expect(result!.segments.last.start, const Duration(minutes: 2));
      expect(result!.duration, const Duration(minutes: 2));
      expect(result!.open, isFalse);
      expect(stored().single['open'], isNot(true));
      session.dispose();
      expect(engine.stops, 1);

      make(async);
      listen(async);
      engine.emit(const MeetingPartial('   '));
      Meeting? empty = Meeting(id: 'x', title: 'x', startedAt: base, locale: 'tr-TR', updatedAt: base);
      session.finish().then((m) => empty = m);
      async.flushMicrotasks();
      expect(empty, isNull);
      expect(meetings.meetings, isEmpty);
      expect(stored(), isEmpty);
      session.dispose();
    });
  });

  test('needsIos26 iken start hiçbir motor çağrısı yapmaz', () {
    fakeAsync((async) {
      make(async, availability: MeetingAvailability.needsIos26);
      session.prepare();
      async.flushMicrotasks();
      expect(session.availability, MeetingAvailability.needsIos26);
      session.start('tr-TR');
      async.flushMicrotasks();
      expect(engine.starts + engine.pauses + engine.resumes + engine.stops, 0);
      expect(session.phase, MeetingPhase.idle);
      expect(meetings.begins, 0);
      session.dispose();
      expect(engine.stops, 0);
    });
  });

  test('dinlerken dispose engine.stop çağırır', () {
    fakeAsync((async) {
      make(async);
      listen(async);
      session.dispose();
      expect(engine.stops, 1);
    });
  });
}
