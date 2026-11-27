/// Task suggestions from a meeting transcript: the transcript is cut into
/// chunks the on-device model can read, and every answer is treated as
/// untrusted input. Nothing here creates a task; the user adds suggestions
/// one by one.
library;

import '../../core/dates.dart';
import '../../core/spoken/parse.dart';
import '../../core/turkish_text.dart' as tt;
import '../../models/task_list.dart';
import 'meeting.dart';
import 'meeting_engine.dart';

/// The longest chunk of transcript sent to the model in one request.
const suggestChunkChars = 3000;

/// The most suggestions one meeting yields.
const maxSuggestions = 20;

/// The longest suggestion title kept.
const _maxTitle = 500;

/// The longest due hint read; the parser never needs more.
const _maxDueHint = 200;

const _paragraphBreak = '\n\n';

/// A validated suggestion, ready to be shown.
class TaskSuggestion {
  const TaskSuggestion({required this.title, required this.quadrant, this.due, this.hasTime = false});

  final String title;
  final Quadrant quadrant;

  /// Only the day counts when [hasTime] is false. Never in the past.
  final DateTime? due;
  final bool hasTime;
}

/// The transcript in chunks of at most [suggestChunkChars] characters.
/// Paragraphs are kept whole and in order; a paragraph longer than a chunk is
/// cut at word boundaries (a single word longer than a chunk is cut hard).
List<String> chunkTranscript(List<MeetingSegment> segments) {
  final chunks = <String>[];
  final buffer = StringBuffer();
  for (final segment in segments) {
    for (final piece in _pieces(segment.text.trim())) {
      if (buffer.isNotEmpty && buffer.length + _paragraphBreak.length + piece.length > suggestChunkChars) {
        chunks.add(buffer.toString());
        buffer.clear();
      }
      if (buffer.isNotEmpty) buffer.write(_paragraphBreak);
      buffer.write(piece);
    }
  }
  if (buffer.isNotEmpty) chunks.add(buffer.toString());
  return chunks;
}

/// [paragraph] (trimmed) cut into pieces of at most [suggestChunkChars].
Iterable<String> _pieces(String paragraph) sync* {
  final space = RegExp(r'\s');
  var rest = paragraph;
  while (rest.length > suggestChunkChars) {
    final cut = rest.lastIndexOf(space, suggestChunkChars);
    final head = cut > 0 ? rest.substring(0, cut).trimRight() : clipText(rest, suggestChunkChars);
    rest = rest.substring(cut > 0 ? cut : head.length).trimLeft();
    yield head;
  }
  if (rest.isNotEmpty) yield rest;
}

/// [raw] made safe to show, or null when it has no usable title. [lang] is
/// 'tr' or 'en'.
TaskSuggestion? validateSuggestion(MeetingSuggestion raw, DateTime now, String lang) {
  final title = clipText(raw.title.replaceAll(RegExp('\r\n|[\r\n  ]'), ' ').trim(), _maxTitle);
  if (title.isEmpty) return null;

  final quadrant = Quadrant.values.asNameMap()[raw.quadrantHint] ?? Quadrant.plan;

  DateTime? due;
  var hasTime = false;
  final hint = raw.dueHint?.trim() ?? '';
  if (hint.isNotEmpty) {
    final parsed = parseSpokenTask(clipText(hint, _maxDueHint), now, lang);
    final at = parsed.due;
    if (at != null && !parsed.isNote) {
      final past = parsed.hasTime ? at.isBefore(now) : at.isBefore(dateOnly(now));
      if (!past) {
        due = at;
        hasTime = parsed.hasTime;
      }
    }
  }
  return TaskSuggestion(title: title, quadrant: quadrant, due: due, hasTime: hasTime);
}

/// Up to [maxSuggestions] validated suggestions for [m], in transcript order.
/// Chunks go to [engine] one at a time; a chunk that fails is skipped.
/// Titles that differ only in case or spacing count once. Empty when the
/// model is not available for the meeting's locale.
Future<List<TaskSuggestion>> suggestTasks(MeetingEngine engine, Meeting m, DateTime now) async {
  final chunks = chunkTranscript(m.segments);
  if (chunks.isEmpty) return const [];
  try {
    if (!await engine.suggestionsAvailable(m.locale)) return const [];
  } catch (_) {
    return const [];
  }

  final lang = m.locale.split('-').first.toLowerCase();
  final seen = <String>{};
  final result = <TaskSuggestion>[];
  for (final chunk in chunks) {
    final List<MeetingSuggestion> raw;
    try {
      raw = await engine.suggest(chunk, m.locale);
    } catch (_) {
      continue;
    }
    for (final r in raw) {
      final s = validateSuggestion(r, now, lang);
      if (s == null || !seen.add(_key(s.title, lang))) continue;
      result.add(s);
      if (result.length == maxSuggestions) return result;
    }
  }
  return result;
}

/// [title] lowercased with its spacing collapsed, for spotting duplicates.
String _key(String title, String lang) =>
    tt.lower(title, turkish: lang == 'tr').split(RegExp(r'\s+')).where((w) => w.isNotEmpty).join(' ');
