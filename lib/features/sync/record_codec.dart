import 'dart:convert';

import '../../models/habit.dart';
import '../../models/note.dart';
import '../../models/reminder.dart';
import '../../models/task.dart';
import '../../models/task_list.dart';
import '../meetings/meeting.dart';
import 'record_index.dart';
import 'snapshot.dart';
import 'sync_record.dart';
import 'zone_ref.dart';

/// The bounds every record from iCloud is checked against. A record past a
/// bound is rejected whole, never cut.
abstract final class SyncLimits {
  static const title = 500;
  static const text = 100000;
  static const subtasks = 200;
  static const tags = 50;
  static const checkins = 4000;
  static const payloadChars = 1000000;
  static const idChars = 128;
  static final minDate = DateTime.utc(2000);
  static final maxDate = DateTime.utc(2100);

  /// A record dated further ahead than this is taken as dated now, so a
  /// wrong clock cannot win every later conflict.
  static const futureSkew = Duration(minutes: 5);
}

/// A record that failed validation: only its key and a code, never its
/// text. [code] is one of `type`, `id`, `zone`, `payload`, `limit`,
/// `date`, `model`.
class Rejected {
  const Rejected(this.key, this.code);

  /// `<type>:<id>` when both were readable, otherwise `#<position>`.
  final String key;
  final String code;
}

/// What [decodeBatch] made of a batch from the bridge.
class Decoded {
  const Decoded(this.records, this.rejected);

  final List<SyncRecord> records;
  final List<Rejected> rejected;
}

/// The models carried by live (not deleted) records.
class RemoteModels {
  const RemoteModels({
    this.lists = const [],
    this.tasks = const [],
    this.notes = const [],
    this.reminders = const [],
    this.habits = const [],
    this.meetings = const [],
  });

  final List<TaskList> lists;
  final List<TaskItem> tasks;
  final List<Note> notes;
  final List<Reminder> reminders;
  final List<Habit> habits;
  final List<Meeting> meetings;
}

/// The record for [item] as iCloud gets it, dated by [entry]. A list goes
/// out under its bare id and a task names its list by the bare id: the
/// local `shared:` namespace never leaves the device.
SyncRecord encodeRecord(RecordType type, String id, SnapshotItem item, IndexEntry entry, {String? assetPath}) {
  final zone = item.zone;
  final payload = Map<String, Object?>.of(item.json);
  final bare = _bareListId(zone);
  if (type == RecordType.list && bare != null) payload['id'] = bare;
  if (type == RecordType.task && bare != null) payload['list'] = bare;
  return SyncRecord(
    type: type,
    id: _wireId(type, id, zone),
    zone: zone,
    updatedAt: entry.updatedAt,
    payload: payload,
    assetPath: type == RecordType.note ? assetPath : null,
  );
}

/// The deletion mark for a record the index knows as [entry].
SyncRecord tombstoneRecord(RecordType type, String id, IndexEntry entry) => SyncRecord(
      type: type,
      id: _wireId(type, id, entry.zone),
      zone: entry.zone,
      updatedAt: entry.updatedAt,
      deleted: true,
    );

String _wireId(RecordType type, String id, ZoneRef zone) =>
    type == RecordType.list ? (_bareListId(zone) ?? id) : id;

/// `list-work` and `shared:<owner>:list-work` → `work`; null for personal.
String? _bareListId(ZoneRef zone) => zone.name.startsWith(_listPrefix) ? zone.name.substring(_listPrefix.length) : null;

const _listPrefix = 'list-';
final _types = {for (final t in RecordType.values) t.name: t};
final _idPattern = RegExp(r'^[A-Za-z0-9_.:-]{1,128}$');

/// Checks every wire record of a batch on its own; a bad one is skipped
/// and reported in [Decoded.rejected] without holding back the rest.
/// Accepted records carry the local ids: a list in a shared zone is
/// `shared:<owner>:<id>`, and a task's `list` comes from its zone, never
/// from its payload. Pure and top level, so it can run in `Isolate.run`.
Decoded decodeBatch(List<Map<String, Object?>> wires, DateTime now) {
  final records = <SyncRecord>[];
  final rejected = <Rejected>[];
  for (var i = 0; i < wires.length; i++) {
    final result = _decode(wires[i], i, now.toUtc());
    switch (result) {
      case SyncRecord r:
        records.add(r);
      case Rejected r:
        rejected.add(r);
    }
  }
  return Decoded(List.unmodifiable(records), List.unmodifiable(rejected));
}

/// A [SyncRecord] or a [Rejected].
Object _decode(Map<String, Object?> w, int position, DateTime now) {
  final type = _types[w['type']];
  final rawId = w['id'];
  final idOk = rawId is String && _idPattern.hasMatch(rawId);
  final key = type != null && idOk ? recordKey(type, rawId) : '#$position';
  Rejected no(String code) => Rejected(key, code);

  if (type == null) return no('type');
  if (!idOk) return no('id');
  final rawZone = w['zone'];
  final zone = rawZone is String ? ZoneRef.parse(rawZone) : null;
  if (zone == null || !_fits(type, rawId, zone)) return no('zone');

  final ms = w['updatedAt'];
  if (ms is! int || ms < SyncLimits.minDate.millisecondsSinceEpoch || ms > SyncLimits.maxDate.millisecondsSinceEpoch) {
    return no('date');
  }
  var updatedAt = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  if (updatedAt.isAfter(now.add(SyncLimits.futureSkew))) updatedAt = now;

  final id = type == RecordType.list ? (zone.localListId ?? rawId) : rawId;
  if (w['deleted'] == true) {
    return SyncRecord(type: type, id: id, zone: zone, updatedAt: updatedAt, deleted: true);
  }

  final text = w['payload'];
  if (text is! String) return no('payload');
  if (text.length > SyncLimits.payloadChars) return no('limit');
  final Object? json;
  try {
    json = jsonDecode(text);
  } on FormatException {
    return no('payload');
  }
  if (json is! Map<String, Object?>) return no('payload');
  final payload = _localPayload(type, id, zone, json);

  if (!_withinLimits(type, payload)) return no('limit');
  if (!_datesInRange(type, payload)) return no('date');
  if (_model(type, payload) == null) return no('model');

  final asset = w['asset'];
  return SyncRecord(
    type: type,
    id: id,
    zone: zone,
    updatedAt: updatedAt,
    payload: payload,
    assetPath: type == RecordType.note && asset is String && asset.isNotEmpty ? asset : null,
  );
}

/// Lists and tasks live only in a list zone, and a list only in its own;
/// everything else only in the private `personal` zone.
bool _fits(RecordType type, String id, ZoneRef zone) => switch (type) {
      RecordType.list => _bareListId(zone) == id,
      RecordType.task => _bareListId(zone) != null,
      _ => zone == ZoneRef.personal,
    };

/// [json] with the record's local id, and for a task the list its zone
/// holds; whatever the payload said is ignored.
Map<String, Object?> _localPayload(RecordType type, String id, ZoneRef zone, Map<String, Object?> json) {
  final p = Map<String, Object?>.of(json);
  p['id'] = id;
  if (type == RecordType.task) p['list'] = zone.localListId;
  return p;
}

int _len(Object? v) => switch (v) {
      final String s => s.length,
      final List<Object?> l => l.length,
      _ => 0,
    };

bool _withinLimits(RecordType type, Map<String, Object?> p) {
  bool short(String field, int max) => _len(p[field]) <= max;
  return switch (type) {
    RecordType.list => short('name', SyncLimits.title),
    RecordType.task => short('title', SyncLimits.title) &&
        short('notes', SyncLimits.text) &&
        short('subtasks', SyncLimits.subtasks) &&
        switch (p['subtasks']) {
          final List<Object?> subs => subs.every((s) => s is! Map || _len(s['title']) <= SyncLimits.title),
          _ => true,
        },
    RecordType.note => short('title', SyncLimits.title) &&
        short('body', SyncLimits.text) &&
        short('tags', SyncLimits.tags) &&
        switch (p['tags']) {
          final List<Object?> tags => tags.every((t) => _len(t) <= SyncLimits.title),
          _ => true,
        },
    RecordType.reminder => short('title', SyncLimits.title) && short('note', SyncLimits.text),
    RecordType.habit => short('name', SyncLimits.title) && short('checkins', SyncLimits.checkins),
    RecordType.meeting => short('title', SyncLimits.title),
  };
}

const _dateFields = {
  RecordType.list: <String>[],
  RecordType.task: ['completedAt', 'due', 'remindAt', 'createdAt', 'reopenedAt'],
  RecordType.note: ['createdAt', 'updatedAt'],
  RecordType.reminder: ['at', 'createdAt'],
  RecordType.habit: ['createdAt'],
  RecordType.meeting: ['startedAt', 'updatedAt'],
};

/// Every date the payload carries reads as a date between
/// [SyncLimits.minDate] and [SyncLimits.maxDate]; absent ones are left to
/// the model.
bool _datesInRange(RecordType type, Map<String, Object?> p) {
  for (final field in _dateFields[type]!) {
    final v = p[field];
    if (v == null) continue;
    final d = v is String ? DateTime.tryParse(v) : null;
    if (d == null || d.isBefore(SyncLimits.minDate) || d.isAfter(SyncLimits.maxDate)) return false;
  }
  return true;
}

/// The model [p] describes, or null when its `fromJson` fails.
Object? _model(RecordType type, Map<String, Object?> p) {
  try {
    return switch (type) {
      RecordType.list => TaskList.fromJson(p),
      RecordType.task => TaskItem.fromJson(p),
      // Tags are cast lazily; read them all so a wrong one fails here.
      RecordType.note => Note.fromJson(p)..tags.toList(),
      RecordType.reminder => Reminder.fromJson(p),
      RecordType.habit => Habit.fromJson(p),
      RecordType.meeting => Meeting.fromJson(p),
    };
  } catch (_) {
    return null;
  }
}

/// The models of the live records in [records], in order. A task's list
/// comes from its zone. A record whose model cannot be read is skipped.
RemoteModels toModels(Iterable<SyncRecord> records) {
  final lists = <TaskList>[];
  final tasks = <TaskItem>[];
  final notes = <Note>[];
  final reminders = <Reminder>[];
  final habits = <Habit>[];
  final meetings = <Meeting>[];
  for (final r in records) {
    if (r.deleted) continue;
    final m = _model(r.type, _localPayload(r.type, r.id, r.zone, r.payload));
    switch (m) {
      case TaskList l:
        lists.add(l);
      case TaskItem t:
        tasks.add(t);
      case Note n:
        notes.add(n);
      case Reminder x:
        reminders.add(x);
      case Habit h:
        habits.add(h);
      case Meeting x:
        meetings.add(x);
    }
  }
  return RemoteModels(
    lists: lists,
    tasks: tasks,
    notes: notes,
    reminders: reminders,
    habits: habits,
    meetings: meetings,
  );
}
