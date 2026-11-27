import 'package:intl/intl.dart';

import '../../l10n/strings.dart';

/// One finished paragraph of a meeting's transcript.
class MeetingSegment {
  const MeetingSegment({required this.start, required this.text});

  /// When the paragraph began, counted from the start of listening (paused
  /// time is not counted).
  final Duration start;
  final String text;

  Map<String, Object?> toJson() => {'start': start.inMilliseconds, 'text': text};

  /// Null when [j] is not a paragraph.
  static MeetingSegment? tryParse(Object? j) {
    if (j is! Map) return null;
    final start = j['start'];
    final text = j['text'];
    if (start is! num || text is! String) return null;
    return MeetingSegment(
      start: _millis(start),
      text: clipText(text, Meeting.maxSegmentChars),
    );
  }
}

/// A meeting note: the text heard while listening. No audio is ever kept.
class Meeting {
  const Meeting({
    required this.id,
    required this.title,
    required this.startedAt,
    this.duration = Duration.zero,
    required this.locale,
    this.segments = const [],
    this.addedTaskIds = const [],
    required this.updatedAt,
    this.open = false,
  });

  static const maxTitle = 500;
  static const maxSegments = 5000;
  static const maxSegmentChars = 4000;

  /// The longest duration or paragraph start a stored meeting can carry.
  static const maxDuration = Duration(hours: 24);

  final String id;
  final String title;
  final DateTime startedAt;

  /// Time spent listening (paused time not counted).
  final Duration duration;

  /// The transcription locale: 'tr-TR' or 'en-US'.
  final String locale;
  final List<MeetingSegment> segments;

  /// Tasks added to the plan from this meeting.
  final List<String> addedTaskIds;
  final DateTime updatedAt;

  /// Listening had not finished when this was last written.
  final bool open;

  /// The paragraphs, separated by a blank line.
  String get transcript => segments.map((s) => s.text).join('\n\n');

  Meeting copyWith({
    String? title,
    Duration? duration,
    String? locale,
    List<MeetingSegment>? segments,
    List<String>? addedTaskIds,
    DateTime? updatedAt,
    bool? open,
  }) =>
      Meeting(
        id: id,
        title: title ?? this.title,
        startedAt: startedAt,
        duration: duration ?? this.duration,
        locale: locale ?? this.locale,
        segments: segments ?? this.segments,
        addedTaskIds: addedTaskIds ?? this.addedTaskIds,
        updatedAt: updatedAt ?? this.updatedAt,
        open: open ?? this.open,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'title': title,
        'startedAt': startedAt.toIso8601String(),
        'duration': duration.inMilliseconds,
        'locale': locale,
        'segments': [for (final s in segments) s.toJson()],
        'addedTaskIds': addedTaskIds,
        'updatedAt': updatedAt.toIso8601String(),
        if (open) 'open': true,
      };

  /// Reads a stored or synced meeting. Throws [FormatException] when a
  /// required field is missing or malformed; unreadable paragraphs are
  /// skipped and every length is capped, so a hostile document cannot grow
  /// without bound.
  factory Meeting.fromJson(Map<String, Object?> j) {
    return Meeting(
      id: _required<String>(j, 'id'),
      title: clipText(_required<String>(j, 'title'), maxTitle),
      startedAt: _date(j, 'startedAt'),
      duration: _millis(j['duration']),
      locale: _required<String>(j, 'locale'),
      segments: switch (j['segments']) {
        final List<Object?> list =>
          List.unmodifiable(list.map(MeetingSegment.tryParse).whereType<MeetingSegment>().take(maxSegments)),
        _ => const [],
      },
      addedTaskIds: switch (j['addedTaskIds']) {
        final List<Object?> ids => List.unmodifiable(ids.whereType<String>()),
        _ => const [],
      },
      updatedAt: _date(j, 'updatedAt'),
      open: j['open'] == true,
    );
  }
}

T _required<T>(Map<String, Object?> j, String key) {
  final v = j[key];
  if (v is T) return v;
  throw FormatException('Meeting: bad $key');
}

DateTime _date(Map<String, Object?> j, String key) =>
    DateTime.tryParse(_required<String>(j, key)) ?? (throw FormatException('Meeting: bad $key'));

/// [v] read as milliseconds: zero when it is not a finite number, otherwise
/// clamped to 0..[Meeting.maxDuration] so a hostile or corrupt value can
/// neither throw nor overflow [Duration].
Duration _millis(Object? v) {
  if (v is! num || !v.isFinite || v <= 0) return Duration.zero;
  final max = Meeting.maxDuration.inMilliseconds;
  return Duration(milliseconds: v >= max ? max : v.toInt());
}

/// [text] cut to at most [max] UTF-16 code units, never splitting a
/// surrogate pair.
String clipText(String text, int max) {
  if (text.length <= max) return text;
  var end = max;
  final last = text.codeUnitAt(end - 1);
  if (last >= 0xD800 && last <= 0xDBFF) end--;
  return text.substring(0, end);
}

/// The title a new meeting gets: "Toplantı — 27 Kas 14:00" /
/// "Meeting — Nov 27 14:00".
String defaultMeetingTitle(S s, DateTime startedAt) {
  final pattern = s.isTr ? 'd MMM HH:mm' : 'MMM d HH:mm';
  return s.meetingDefaultTitle(DateFormat(pattern, s.locale).format(startedAt));
}
