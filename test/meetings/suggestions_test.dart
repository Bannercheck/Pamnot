import 'package:flutter_test/flutter_test.dart';
import 'package:pamnot/features/meetings/meeting.dart';
import 'package:pamnot/features/meetings/meeting_engine.dart';
import 'package:pamnot/features/meetings/suggestions.dart';
import 'package:pamnot/models/task_list.dart';

import '../support/fake_meeting_engine.dart';

/// Answers each [suggest] call from [script] in order; an [Exception] entry
/// is thrown instead of returned.
class _ScriptedEngine extends FakeMeetingEngine {
  _ScriptedEngine(this.script);
  final List<Object> script;

  @override
  Future<List<MeetingSuggestion>> suggest(String text, String locale) async {
    final answer = script[suggestCalls.length];
    suggestCalls.add((text, locale));
    if (answer is Exception) throw answer;
    return answer as List<MeetingSuggestion>;
  }
}

MeetingSegment _seg(String text) => MeetingSegment(start: Duration.zero, text: text);

Meeting _meeting(List<MeetingSegment> segments) => Meeting(
      id: 'm1',
      title: 'Toplantı',
      startedAt: DateTime(2026, 11, 27, 14),
      locale: 'tr-TR',
      segments: segments,
      updatedAt: DateTime(2026, 11, 27, 15),
    );

MeetingSuggestion _raw(String title, {String? due, String quadrant = 'plan'}) =>
    MeetingSuggestion(title: title, dueHint: due, quadrantHint: quadrant);

/// A paragraph of [n] characters made of words, distinct per [tag].
String _paragraph(int n, String tag) {
  final b = StringBuffer();
  while (b.length < n) {
    if (b.isNotEmpty) b.write(' ');
    b.write('$tag${b.length}');
  }
  return b.toString().substring(0, n).trimRight().padRight(n, 'x');
}

void main() {
  final now = DateTime(2026, 11, 27, 14);

  test('chunkTranscript: 7 000 karakter 3 bölüm; hiçbir bölüm 3 000\'i aşmaz; paragraf ortadan bölünmez', () {
    final paragraphs = [for (var i = 0; i < 14; i++) _paragraph(500, 'p$i-')];
    expect(paragraphs.fold<int>(0, (n, p) => n + p.length), 7000);

    final chunks = chunkTranscript([for (final p in paragraphs) _seg(p)]);

    expect(chunks, hasLength(3));
    for (final c in chunks) {
      expect(c.length, lessThanOrEqualTo(suggestChunkChars));
    }
    for (final p in paragraphs) {
      expect(chunks.where((c) => c.contains(p)), hasLength(1), reason: 'paragraph kept whole');
    }
    expect(chunks.join('\n\n'), paragraphs.join('\n\n'), reason: 'order and text kept');
  });

  test('chunkTranscript: 9 000 karakterlik tek paragraf kelime sınırında bölünür', () {
    final words = [for (var i = 0; i < 1000; i++) 'kelime${i.toString().padLeft(2, '0')}'];
    final paragraph = words.join(' ');
    expect(paragraph.length, greaterThan(9000));

    final chunks = chunkTranscript([_seg(paragraph)]);

    expect(chunks.length, greaterThanOrEqualTo(3));
    for (final c in chunks) {
      expect(c.length, lessThanOrEqualTo(suggestChunkChars));
      expect(c, isNot(startsWith(' ')));
      expect(c, isNot(endsWith(' ')));
    }
    expect(chunks.expand((c) => c.split(' ')).toList(), words, reason: 'no word cut');
  });

  test('chunkTranscript: boş paragraflar atlanır; tek uzun kelime sert kesilir', () {
    expect(chunkTranscript([_seg('   '), _seg('')]), isEmpty);
    final chunks = chunkTranscript([_seg('a' * 3500)]);
    expect(chunks.map((c) => c.length), [3000, 500]);
  });

  test('validateSuggestion: quadrantHint "urgent!!" → plan; "doNow" → doNow', () {
    expect(validateSuggestion(_raw('Ara', quadrant: 'urgent!!'), now, 'tr')!.quadrant, Quadrant.plan);
    expect(validateSuggestion(_raw('Ara', quadrant: 'doNow'), now, 'tr')!.quadrant, Quadrant.doNow);
    expect(validateSuggestion(_raw('Ara', quadrant: 'delegate'), now, 'tr')!.quadrant, Quadrant.delegate);
  });

  test('validateSuggestion: 800 karakter başlık 500\'e kesilir; yalnız boşluk → null; "\\n" boşluk olur', () {
    expect(validateSuggestion(_raw('a' * 800), now, 'tr')!.title, hasLength(500));
    expect(validateSuggestion(_raw('  \n\t '), now, 'tr'), isNull);
    expect(validateSuggestion(_raw('Rapor\ngönder\r\nhemen'), now, 'tr')!.title, 'Rapor gönder hemen');
    expect(validateSuggestion(_raw('  Rapor gönder  '), now, 'tr')!.title, 'Rapor gönder');
  });

  test('validateSuggestion: dueHint "yarın 10:00" vadeyi verir; "dün" ve anlamsız metin vadesiz', () {
    final s = validateSuggestion(_raw('Rapor gönder', due: 'yarın 10:00'), now, 'tr')!;
    expect(s.due, DateTime(2026, 11, 28, 10));
    expect(s.hasTime, isTrue);

    for (final hint in ['dün', 'qwzx blorp', '', null]) {
      final v = validateSuggestion(_raw('Rapor gönder', due: hint), now, 'tr')!;
      expect(v.due, isNull, reason: '$hint');
      expect(v.hasTime, isFalse, reason: '$hint');
    }
  });

  test('validateSuggestion: geçmiş vade yok sayılır', () {
    final evening = DateTime(2026, 11, 27, 22);
    final v = validateSuggestion(_raw('Ara', due: 'bugün 10:00'), evening, 'tr')!;
    expect(v.due, isNull);
    final today = validateSuggestion(_raw('Ara', due: 'bugün'), evening, 'tr')!;
    expect(today.due, DateTime(2026, 11, 27), reason: 'a date-only due today is not past');
  });

  test('suggestTasks: üç bölümden biri hata verince diğer ikisinin önerileri döner', () async {
    final m = _meeting([for (var i = 0; i < 3; i++) _seg(_paragraph(2500, 'p$i-'))]);
    final engine = _ScriptedEngine([
      [_raw('Birinci')],
      Exception('model'),
      [_raw('Üçüncü')],
    ]);

    final result = await suggestTasks(engine, m, now);

    expect(engine.suggestCalls, hasLength(3));
    expect(engine.suggestCalls.every((c) => c.$2 == 'tr-TR'), isTrue);
    expect(result.map((s) => s.title), ['Birinci', 'Üçüncü']);
  });

  test('suggestTasks: bölümler sırayla gider, aynı anda tek istek', () async {
    var inFlight = 0, maxInFlight = 0;
    final engine = _ConcurrencyEngine(() {
      inFlight++;
      if (inFlight > maxInFlight) maxInFlight = inFlight;
    }, () => inFlight--);
    final m = _meeting([for (var i = 0; i < 3; i++) _seg(_paragraph(2500, 'p$i-'))]);

    await suggestTasks(engine, m, now);

    expect(engine.suggestCalls, hasLength(3));
    expect(maxInFlight, 1);
  });

  test('suggestTasks: "Rapor gönder" ve " rapor  gönder " tek öneri; 30 öneri 20\'ye iner', () async {
    final m = _meeting([_seg('Kısa bir toplantı.')]);
    final dup = FakeMeetingEngine()..suggestions = [_raw('Rapor gönder'), _raw(' rapor  gönder '), _raw('RAPOR GÖNDER')];
    final once = await suggestTasks(dup, m, now);
    expect(once.map((s) => s.title), ['Rapor gönder']);

    final many = FakeMeetingEngine()..suggestions = [for (var i = 0; i < 30; i++) _raw('Görev $i')];
    final capped = await suggestTasks(many, m, now);
    expect(capped, hasLength(maxSuggestions));
    expect(capped.first.title, 'Görev 0');
    expect(capped.last.title, 'Görev 19');
  });

  test('suggestTasks: suggestionsAvailable false ise suggest hiç çağrılmaz', () async {
    final engine = FakeMeetingEngine()
      ..suggestionsReady = false
      ..suggestions = [_raw('Rapor gönder')];

    final result = await suggestTasks(engine, _meeting([_seg('Rapor gönderilecek.')]), now);

    expect(result, isEmpty);
    expect(engine.suggestCalls, isEmpty);
  });

  test('suggestTasks: boş transkriptte motor çağrılmaz; geçersiz öneriler atlanır', () async {
    final empty = FakeMeetingEngine()..suggestions = [_raw('X')];
    expect(await suggestTasks(empty, _meeting(const []), now), isEmpty);
    expect(empty.suggestCalls, isEmpty);

    final engine = FakeMeetingEngine()..suggestions = [_raw('   '), _raw('Ara')];
    final result = await suggestTasks(engine, _meeting([_seg('Toplantı')]), now);
    expect(result.map((s) => s.title), ['Ara']);
  });
}

class _ConcurrencyEngine extends FakeMeetingEngine {
  _ConcurrencyEngine(this.enter, this.leave);
  final void Function() enter, leave;

  @override
  Future<List<MeetingSuggestion>> suggest(String text, String locale) async {
    suggestCalls.add((text, locale));
    enter();
    await Future<void>.delayed(Duration.zero);
    leave();
    return const [];
  }
}
