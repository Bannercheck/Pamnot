import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../../core/turkish_text.dart';
import '../../data/store.dart';
import 'meeting.dart';

/// The meeting notes kept on this device, stored as one document under
/// [storeKey]: `{'v': 1, 'items': [...]}`.
///
/// A new meeting and each finished paragraph are written at once, so a crash
/// loses at most the paragraph being heard. Other changes are gathered for
/// [saveDelay]. A failed write never throws; it is retried after
/// [retryDelay] and nothing pending is lost.
class MeetingsController extends ChangeNotifier {
  MeetingsController({required this.store, required this._now, String Function()? newId})
    : _newId = newId ?? const Uuid().v4;

  /// Where the document under [storeKey] is kept.
  final KeyValueStore store;

  static const storeKey = 'meetings';
  static const _version = 1;
  static const saveDelay = Duration(milliseconds: 400);
  static const retryDelay = Duration(seconds: 3);

  final DateTime Function() _now;
  final String Function() _newId;

  /// Newest first (by [Meeting.startedAt]).
  final List<Meeting> _meetings = [];

  /// Lowercased, folded title and transcript per meeting, for [search].
  /// Meetings are immutable, so an entry never goes stale.
  final _searchText = Expando<String>('Meeting search text');

  bool _dirty = false;
  Timer? _saveTimer;
  Future<void>? _saving;
  bool _disposed = false;

  /// Newest first.
  UnmodifiableListView<Meeting> get meetings => UnmodifiableListView(_meetings);

  /// True once [load] has read the stored meetings. Until then the list is
  /// empty only because nothing was read, so sync must not send it.
  bool get loaded => _loaded;
  bool _loaded = false;

  /// Reads the stored meetings. A corrupt document means no meetings; a
  /// corrupt item is skipped. A meeting left open (the app stopped while
  /// listening) is closed with the start of its last paragraph as its
  /// duration, or dropped when it has no paragraph.
  Future<void> load() async {
    final raw = await store.read(storeKey);
    final loaded = <Meeting>[];
    final seen = <String>{};
    var repaired = false;
    for (final item in _decodeItems(raw)) {
      final Meeting m;
      try {
        m = Meeting.fromJson(item);
      } on FormatException {
        repaired = true;
        continue;
      }
      if (!seen.add(m.id)) {
        repaired = true;
        continue;
      }
      if (!m.open) {
        loaded.add(m);
      } else {
        repaired = true;
        if (m.segments.isNotEmpty) {
          loaded.add(m.copyWith(open: false, duration: m.segments.last.start, updatedAt: _now()));
        }
      }
    }
    _meetings
      ..clear()
      ..addAll(loaded);
    _loaded = true;
    _sort();
    if (repaired) _changed();
    _notify();
  }

  Meeting? byId(String id) {
    final i = _indexOf(id);
    return i < 0 ? null : _meetings[i];
  }

  /// Meetings whose title or transcript contains [query], ignoring case
  /// (Turkish I/İ included) and Turkish diacritics. An empty query returns
  /// every meeting.
  List<Meeting> search(String query) {
    final q = _normalize(query.trim());
    if (q.isEmpty) return List.of(_meetings);
    return [
      for (final m in _meetings)
        if ((_searchText[m] ??= _normalize('${m.title}\n${m.transcript}')).contains(q)) m,
    ];
  }

  /// Starts a meeting and writes it at once.
  Meeting begin({required String title, required String locale}) {
    final now = _now();
    final m = Meeting(
      id: _newId(),
      title: clipText(title, Meeting.maxTitle),
      startedAt: now,
      locale: locale,
      updatedAt: now,
      open: true,
    );
    _meetings.insert(0, m);
    _sort();
    _notify();
    _dirty = true;
    unawaited(flush());
    return m;
  }

  /// Adds a finished paragraph and writes it before completing.
  Future<void> appendSegment(String id, MeetingSegment s) async {
    final i = _indexOf(id);
    if (i < 0) return;
    final m = _meetings[i];
    if (m.segments.length >= Meeting.maxSegments) return;
    final segment = MeetingSegment(
      start: s.start > Meeting.maxDuration ? Meeting.maxDuration : s.start,
      text: clipText(s.text, Meeting.maxSegmentChars),
    );
    _meetings[i] = m.copyWith(segments: List.unmodifiable([...m.segments, segment]), updatedAt: _now());
    _notify();
    _dirty = true;
    await flush();
  }

  /// Ends listening. Written at once, like [begin].
  Future<void> finish(String id, Duration duration) async {
    final i = _indexOf(id);
    if (i < 0) return;
    final d = duration.isNegative ? Duration.zero : (duration > Meeting.maxDuration ? Meeting.maxDuration : duration);
    _meetings[i] = _meetings[i].copyWith(open: false, duration: d, updatedAt: _now());
    _notify();
    _dirty = true;
    await flush();
  }

  /// A blank title is ignored.
  void rename(String id, String title) {
    final i = _indexOf(id);
    final t = clipText(title.trim(), Meeting.maxTitle);
    if (i < 0 || t.isEmpty || t == _meetings[i].title) return;
    _meetings[i] = _meetings[i].copyWith(title: t, updatedAt: _now());
    _changed();
    _notify();
  }

  /// Records that [taskId] was added to the plan from this meeting.
  void markAdded(String id, String taskId) {
    final i = _indexOf(id);
    if (i < 0 || _meetings[i].addedTaskIds.contains(taskId)) return;
    final m = _meetings[i];
    _meetings[i] = m.copyWith(addedTaskIds: List.unmodifiable([...m.addedTaskIds, taskId]), updatedAt: _now());
    _changed();
    _notify();
  }

  /// Removes the meeting and returns it so it can be [restore]d.
  Meeting? delete(String id) {
    final i = _indexOf(id);
    if (i < 0) return null;
    final m = _meetings.removeAt(i);
    _changed();
    _notify();
    return m;
  }

  /// Puts back a meeting removed by [delete]. Ignored when one with the
  /// same id is already here.
  void restore(Meeting m) {
    if (_indexOf(m.id) >= 0) return;
    _meetings.add(m);
    _sort();
    _changed();
    _notify();
  }

  /// Applies meetings received from another device: [upserts] replace or add
  /// by id, [removed] ids are dropped. Listeners hear once.
  void applyRemote(List<Meeting> upserts, Set<String> removed) {
    if (upserts.isEmpty && removed.isEmpty) return;
    final byId = <String, Meeting>{for (final m in _meetings) m.id: m};
    for (final m in upserts) {
      byId[m.id] = m;
    }
    byId.removeWhere((id, _) => removed.contains(id));
    _meetings
      ..clear()
      ..addAll(byId.values);
    _sort();
    _changed();
    _notify();
  }

  /// Writes pending changes now. Never throws; a failed write is retried
  /// after [retryDelay].
  Future<void> flush() async {
    _saveTimer?.cancel();
    while (_saving != null) {
      await _saving;
    }
    if (!_dirty) return;
    _dirty = false;
    final done = Completer<void>();
    _saving = done.future;
    try {
      await store.write(storeKey, _encode());
    } catch (e) {
      debugPrint('Meetings save failed, will retry: ${e.runtimeType}');
      _dirty = true;
      if (!_disposed) _saveTimer = Timer(retryDelay, () => unawaited(flush()));
    } finally {
      _saving = null;
      done.complete();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _saveTimer?.cancel();
    super.dispose();
  }

  int _indexOf(String id) => _meetings.indexWhere((m) => m.id == id);

  void _sort() => _meetings.sort((a, b) => b.startedAt.compareTo(a.startedAt));

  /// Marks the document changed and writes it after [saveDelay].
  void _changed() {
    _dirty = true;
    if (_disposed) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(saveDelay, () => unawaited(flush()));
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  String _encode() => jsonEncode({
    'v': _version,
    'items': [for (final m in _meetings) m.toJson()],
  });

  static String _normalize(String s) => fold(lower(s));

  /// The item maps of a stored document; empty when it is missing or corrupt.
  static Iterable<Map<String, Object?>> _decodeItems(String? raw) {
    if (raw == null) return const [];
    final Object? doc;
    try {
      doc = jsonDecode(raw);
    } on FormatException {
      return const [];
    }
    if (doc is! Map || doc['items'] is! List) return const [];
    return (doc['items'] as List).whereType<Map<String, Object?>>();
  }
}
