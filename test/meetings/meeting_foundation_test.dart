import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:pamnot/features/meetings/meeting.dart';
import 'package:pamnot/features/meetings/meeting_engine.dart';
import 'package:pamnot/l10n/strings.dart';
import 'package:pamnot/models/settings.dart';

import '../support/fake_meeting_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => initializeDateFormatting());

  final started = DateTime(2026, 11, 27, 14, 0);

  Meeting sample({bool open = false}) => Meeting(
        id: 'm1',
        title: 'Haftalık',
        startedAt: started,
        duration: const Duration(minutes: 42),
        locale: 'tr-TR',
        segments: const [
          MeetingSegment(start: Duration.zero, text: 'Merhaba.'),
          MeetingSegment(start: Duration(seconds: 75), text: 'Bütçe konuşuldu.'),
        ],
        addedTaskIds: const ['t1'],
        updatedAt: DateTime(2026, 11, 27, 14, 42),
        open: open,
      );

  test('Meeting JSON gidiş dönüşü; open false iken yazılmaz; bilinmeyen alanlar yok sayılır', () {
    final m = sample();
    final j = m.toJson();
    expect(j.containsKey('open'), isFalse);
    expect(j['duration'], 42 * 60 * 1000);
    expect(j['segments'], [
      {'start': 0, 'text': 'Merhaba.'},
      {'start': 75000, 'text': 'Bütçe konuşuldu.'},
    ]);

    final back = Meeting.fromJson({...j, 'unknown': 1, 'deleted': true});
    expect(back.toJson(), j);
    expect(back.open, isFalse);
    expect(back.transcript, 'Merhaba.\n\nBütçe konuşuldu.');

    final open = sample(open: true);
    expect(open.toJson()['open'], isTrue);
    expect(Meeting.fromJson(open.toJson()).open, isTrue);

    final renamed = m.copyWith(title: 'Yeni', open: true);
    expect(renamed.title, 'Yeni');
    expect(renamed.open, isTrue);
    expect(renamed.segments, m.segments);
  });

  test('Meeting.fromJson: zorunlu alan eksikse FormatException; bozuk paragraf atlanır', () {
    final j = sample().toJson();
    for (final key in ['id', 'title', 'startedAt', 'locale', 'updatedAt']) {
      expect(() => Meeting.fromJson({...j}..remove(key)), throwsFormatException, reason: key);
    }
    expect(() => Meeting.fromJson({...j, 'startedAt': 'dün'}), throwsFormatException);
    final m = Meeting.fromJson({
      ...j,
      'duration': -5,
      'segments': [
        {'start': 1000, 'text': 'iyi'},
        {'start': 'x', 'text': 'kötü'},
        {'text': 'başsız'},
        'metin',
        {'start': -3, 'text': 'eksi'},
      ],
      'addedTaskIds': ['t1', 2, 't2'],
    });
    expect(m.duration, Duration.zero);
    expect(m.segments.map((s) => s.text), ['iyi', 'eksi']);
    expect(m.segments.last.start, Duration.zero);
    expect(m.addedTaskIds, ['t1', 't2']);
  });

  test('Meeting.fromJson: sonlu olmayan ya da aşırı büyük süre 0..24 saate sıkıştırılır, hata atmaz', () {
    final j = sample().toJson();
    for (final bad in [double.infinity, double.negativeInfinity, double.nan]) {
      final m = Meeting.fromJson({
        ...j,
        'duration': bad,
        'segments': [
          {'start': bad, 'text': 'x'},
        ],
      });
      expect(m.duration, Duration.zero, reason: '$bad');
      expect(m.segments.single.start, Duration.zero, reason: '$bad');
    }
    final huge = Meeting.fromJson({
      ...j,
      'duration': 1e300,
      'segments': [
        {'start': 1e300, 'text': 'x'},
        {'start': 90000000, 'text': 'y'},
        {'start': 1500.7, 'text': 'z'},
      ],
    });
    expect(huge.duration, Meeting.maxDuration);
    expect(huge.segments.map((s) => s.start),
        [Meeting.maxDuration, Meeting.maxDuration, const Duration(milliseconds: 1500)]);
    // A JSON literal that overflows a double decodes to Infinity.
    final decoded = Meeting.fromJson({
      ...j,
      ...jsonDecode('{"duration": 1e999, "segments": [{"start": 1e999, "text": "x"}]}') as Map<String, Object?>,
    });
    expect(decoded.duration, Duration.zero);
    expect(decoded.segments.single.start, Duration.zero);
  });

  test("Meeting.fromJson: 5 001 paragraf 5 000'e, 4 001 karakterlik paragraf 4 000'e, 501 karakter başlık 500'e kırpılır",
      () {
    final j = sample().toJson();
    final m = Meeting.fromJson({
      ...j,
      'title': 'a' * 501,
      'segments': [
        {'start': 0, 'text': 'b' * 4001},
        for (var i = 1; i <= 5000; i++) {'start': i, 'text': 'p$i'},
      ],
    });
    expect(m.title.length, Meeting.maxTitle);
    expect(m.segments.length, Meeting.maxSegments);
    expect(m.segments.first.text.length, Meeting.maxSegmentChars);
    expect(m.segments.last.text, 'p4999');
    // A cut never splits a surrogate pair.
    final emoji = Meeting.fromJson({...j, 'title': '${'a' * 499}\u{1F600}'});
    expect(emoji.title, 'a' * 499);
  });

  test('defaultMeetingTitle: TR "Toplantı — 27 Kas 14:00", EN "Meeting — Nov 27 14:00"', () {
    expect(defaultMeetingTitle(S.tr, started), 'Toplantı — 27 Kas 14:00');
    expect(defaultMeetingTitle(S.en, started), 'Meeting — Nov 27 14:00');
  });

  test('NoMeetingEngine: unsupported, olay yok, suggest boş', () async {
    final e = NoMeetingEngine();
    final events = <MeetingEvent>[];
    final sub = e.events.listen(events.add);
    expect(await e.availability(), MeetingAvailability.unsupported);
    expect(await e.suggestionsAvailable('tr-TR'), isFalse);
    await e.start('tr-TR');
    await e.pause();
    await e.resume();
    await e.stop();
    expect(await e.suggest('metin', 'tr-TR'), isEmpty);
    await pumpEventQueue();
    expect(events, isEmpty);
    await sub.cancel();
  });

  group('MethodChannelMeetingEngine', () {
    const channel = MethodChannel('app.pamnot/meeting');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<MethodCall> calls;

    setUp(() {
      calls = [];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return switch (call.method) {
          'availability' => 'needsIos26',
          'suggestionsAvailable' => true,
          'suggest' => [
              {'title': 'Raporu gönder', 'dueHint': 'yarın', 'quadrantHint': 'doNow'},
              {'title': 'Sunum', 'quadrantHint': 'plan'},
              {'dueHint': 'başlıksız'},
              'bozuk',
              {'title': 5, 'quadrantHint': 'plan'},
            ],
          _ => null,
        };
      });
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      channel.setMethodCallHandler(null);
    });

    Future<void> nativeSends(Object? args, {String method = 'event'}) => messenger.handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
          (_) {},
        );

    test('bilinmeyen type ve eksik alanlı olay yok sayılır; "final" MeetingFinal olur', () async {
      final e = MethodChannelMeetingEngine();
      final events = <MeetingEvent>[];
      final sub = e.events.listen(events.add);

      await nativeSends({'type': 'weird', 'text': 'x'});
      await nativeSends({'type': 'final', 'text': 'eksik başlangıç'});
      await nativeSends({'type': 'final', 'start': 5});
      await nativeSends({'type': 'partial'});
      await nativeSends({'type': 'level'});
      await nativeSends({'type': 'error'});
      await nativeSends({'text': 'tipsiz'});
      await nativeSends('metin');
      await nativeSends(null);
      await nativeSends({'type': 'partial', 'text': 'x'}, method: 'other');
      await pumpEventQueue();
      expect(events, isEmpty);

      await nativeSends({'type': 'partial', 'text': 'Merh'});
      await nativeSends({'type': 'final', 'text': 'Merhaba.', 'start': 1500});
      await nativeSends({'type': 'level', 'level': 1.7});
      await nativeSends({'type': 'battery', 'level': 0.15});
      await nativeSends({'type': 'interrupted'});
      await nativeSends({'type': 'error', 'code': 'mic_denied'});
      await nativeSends({'type': 'error', 'code': 'something_else'});
      await pumpEventQueue();

      expect(events, hasLength(7));
      expect((events[0] as MeetingPartial).text, 'Merh');
      final fin = events[1] as MeetingFinal;
      expect(fin.text, 'Merhaba.');
      expect(fin.start, const Duration(milliseconds: 1500));
      expect((events[2] as MeetingLevel).level, 1.0);
      expect((events[3] as MeetingBattery).level, 0.15);
      expect(events[4], isA<MeetingInterrupted>());
      expect((events[5] as MeetingError).code, 'mic_denied');
      expect((events[6] as MeetingError).code, 'failed');
      await sub.cancel();
    });

    test('metotlar sözleşmedeki argümanlarla çağrılır; öneriler süzülür', () async {
      final e = MethodChannelMeetingEngine();
      expect(await e.availability(), MeetingAvailability.needsIos26);
      expect(await e.suggestionsAvailable('en-US'), isTrue);
      await e.start('tr-TR');
      await e.pause();
      await e.resume();
      await e.stop();
      final s = await e.suggest('metin', 'tr-TR');
      expect(s.map((x) => x.title), ['Raporu gönder', 'Sunum']);
      expect(s.first.dueHint, 'yarın');
      expect(s.first.quadrantHint, 'doNow');
      expect(s.last.dueHint, isNull);
      expect(calls.map((c) => c.method),
          ['availability', 'suggestionsAvailable', 'start', 'pause', 'resume', 'stop', 'suggest']);
      expect(calls[1].arguments, {'locale': 'en-US'});
      expect(calls[2].arguments, {'locale': 'tr-TR'});
      expect(calls[6].arguments, {'text': 'metin', 'locale': 'tr-TR'});
    });

    test('kanal yoksa availability unsupported, suggestionsAvailable false', () async {
      messenger.setMockMethodCallHandler(channel, null);
      final e = MethodChannelMeetingEngine();
      expect(await e.availability(), MeetingAvailability.unsupported);
      expect(await e.suggestionsAvailable('tr-TR'), isFalse);
    });
  });

  test('createMeetingEngine: iOS dışında NoMeetingEngine', () {
    expect(createMeetingEngine(), isA<NoMeetingEngine>());
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      const MethodChannel('app.pamnot/meeting').setMethodCallHandler(null);
    });
    expect(createMeetingEngine(), isA<MethodChannelMeetingEngine>());
  });

  test('FakeMeetingEngine sayaçları ve emit', () async {
    final e = FakeMeetingEngine();
    final events = <MeetingEvent>[];
    e.events.listen(events.add);
    await e.start('tr-TR');
    await e.pause();
    await e.resume();
    await e.stop();
    e.emit(const MeetingFinal(text: 'a', start: Duration.zero));
    expect([e.starts, e.pauses, e.resumes, e.stops], [1, 1, 1, 1]);
    expect(events, hasLength(1));
    expect(await e.availability(), MeetingAvailability.ready);
  });

  test('AppSettings.meetingLocale: "fr-FR" okunursa ""', () {
    expect(const AppSettings().meetingLocale, '');
    expect(AppSettings.fromJson(const {'meetingLocale': 'fr-FR'}).meetingLocale, '');
    expect(AppSettings.fromJson(const {'meetingLocale': 5}).meetingLocale, '');
    final en = const AppSettings().copyWith(meetingLocale: 'en-US');
    expect(AppSettings.fromJson(en.toJson()).meetingLocale, 'en-US');
    expect(const AppSettings(meetingLocale: 'xx').meetingLocale, '');
    expect(en.copyWith(meetingLocale: 'tr-TR').meetingLocale, 'tr-TR');
  });

  test('K3 metinleri TR ve EN', () {
    expect(S.tr.meetings, 'Toplantılar');
    expect(S.en.meetings, 'Meetings');
    expect(S.tr.meetingElapsed('12:05'), 'Süre 12:05');
    expect(S.en.meetingDefaultTitle('Nov 27 14:00'), 'Meeting — Nov 27 14:00');
    expect(S.tr.meetingBatteryLow, "Pil %20'nin altında. Uzun bir toplantıda şarja takmak iyi olur.");
    expect(S.en.meetingOnDevice, 'No audio is saved; only the text is kept on this device.');
    expect(S.tr.notesSegment, 'Notlar');
  });
}
