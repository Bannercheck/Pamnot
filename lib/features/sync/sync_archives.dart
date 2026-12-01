import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../data/store.dart';
import '../../models/habit.dart';
import '../../models/ink.dart';
import '../../models/note.dart';
import '../../models/reminder.dart';
import '../../models/task.dart';
import '../../models/task_list.dart';
import '../../state/app_controller.dart';
import '../meetings/meeting.dart';
import '../meetings/meetings_controller.dart';
import 'remote_batch.dart';
import 'zone_ref.dart';

/// One archive an account change left on this device (`archiveLocalData`):
/// its documents are `archive_<stamp>_<key>` for each of [keys].
class ArchiveEntry {
  const ArchiveEntry({required this.stamp, required this.at, required this.keys, this.counts = const {}});

  /// `yyyyMMddHHmmss`, local time of the archive.
  final String stamp;
  final DateTime at;

  /// The archived document keys (`tasks`, `ink_<id>`, …).
  final List<String> keys;

  /// Items per kind when it was archived: `lists`, `tasks`, `notes`,
  /// `reminders`, `habits`, `meetings`.
  final Map<String, int> counts;

  int count(String kind) => counts[kind] ?? 0;

  Map<String, Object?> toJson() => {'stamp': stamp, 'at': at.millisecondsSinceEpoch, 'keys': keys, 'counts': counts};

  static ArchiveEntry? fromJson(Object? j) {
    if (j is! Map) return null;
    final stamp = j['stamp'], at = j['at'], keys = j['keys'], counts = j['counts'];
    if (stamp is! String || at is! int || keys is! List) return null;
    return ArchiveEntry(
      stamp: stamp,
      at: DateTime.fromMillisecondsSinceEpoch(at),
      keys: keys.whereType<String>().toList(),
      counts: {
        if (counts is Map)
          for (final e in counts.entries)
            if (e.key is String && e.value is int) e.key as String: e.value as int,
      },
    );
  }
}

/// What a restore added to the device.
typedef RestoreCounts = Map<String, int>;

/// The archives on this device, listed in [storeKey] (newest first), and
/// what Settings > iCloud > Archived data does with them.
class SyncArchives {
  SyncArchives(this.store);

  final KeyValueStore store;

  static const storeKey = 'sync_archives';

  /// The archives; a missing or unreadable list is empty.
  Future<List<ArchiveEntry>> load() async {
    final doc = await store.read(storeKey);
    if (doc == null) return [];
    try {
      final j = jsonDecode(doc);
      final items = j is Map ? j['items'] : null;
      if (items is! List) return [];
      return [for (final i in items) ?ArchiveEntry.fromJson(i)]..sort((a, b) => b.at.compareTo(a.at));
    } on FormatException {
      debugPrint('Archive list unreadable');
      return [];
    }
  }

  Future<void> _save(List<ArchiveEntry> entries) =>
      store.write(storeKey, jsonEncode({'v': 1, 'items': [for (final e in entries) e.toJson()]}));

  /// Lists [entry]; an archive with the same stamp is replaced.
  Future<void> add(ArchiveEntry entry) async {
    final all = await load()
      ..removeWhere((e) => e.stamp == entry.stamp)
      ..insert(0, entry);
    await _save(all);
  }

  /// Deletes the archive's documents and its place in the list.
  Future<void> delete(ArchiveEntry entry) async {
    for (final key in entry.keys) {
      await store.delete('archive_${entry.stamp}_$key');
    }
    await _save((await load())..removeWhere((e) => e.stamp == entry.stamp));
  }

  /// Adds the archive's items to the device as new local changes (sync then
  /// sends them to the current account). An item already here stays as it
  /// is, unless it is a note or meeting the archive has a newer version of.
  /// Lists shared by other people, and their tasks, are not brought back:
  /// they belong to the old account's shares. The archive stays listed.
  Future<RestoreCounts> restore(ArchiveEntry entry, AppController app, MeetingsController meetings) async {
    Future<List<Map<String, Object?>>> items(String key) async {
      if (!entry.keys.contains(key)) return const [];
      final doc = await store.read('archive_${entry.stamp}_$key');
      if (doc == null) return const [];
      final j = jsonDecode(doc);
      final list = (j is Map ? j['items'] : j) as List? ?? const [];
      return [for (final e in list) (e as Map).cast<String, Object?>()];
    }

    List<T> parse<T>(List<Map<String, Object?>> raw, T Function(Map<String, Object?>) f) => [
      for (final j in raw)
        if (_tryParse(j, f) case final T x) x,
    ];

    final lists = parse(await items('lists'), TaskList.fromJson);
    final tasks = parse(await items('tasks'), TaskItem.fromJson);
    final notes = parse(await items('notes'), Note.fromJson);
    final reminders = parse(await items('reminders'), Reminder.fromJson);
    final habits = parse(await items('habits'), Habit.fromJson);
    final archivedMeetings = parse(await items(MeetingsController.storeKey), Meeting.fromJson);

    final listIds = {for (final l in app.lists) l.id};
    final taskIds = {for (final t in app.tasks) t.id};
    final localNotes = {for (final n in app.notes) n.id: n};
    final reminderIds = {for (final r in app.reminders) r.id};
    final habitIds = {for (final h in app.habits) h.id};
    final localMeetings = {for (final m in meetings.meetings) m.id: m};

    final newLists = [
      for (final l in lists)
        if (!ZoneRef.isSharedListId(l.id) && !listIds.contains(l.id)) l,
    ];
    final newTasks = [
      for (final t in tasks)
        if (!ZoneRef.isSharedListId(t.listId) && !taskIds.contains(t.id)) t,
    ];
    final newNotes = <Note>[];
    final inkChanged = <String>{};
    for (final n in notes) {
      final here = localNotes[n.id];
      if (here != null && !n.updatedAt.isAfter(here.updatedAt)) continue;
      var note = n;
      if (entry.keys.contains('ink_${n.id}')) {
        final ink = await store.read('archive_${entry.stamp}_ink_${n.id}');
        if (ink != null) {
          try {
            note = n.copyWith(ink: InkCodec.decode(ink));
          } catch (e) {
            debugPrint('Archived ink unreadable: ${e.runtimeType}');
          }
        }
      }
      newNotes.add(note);
      inkChanged.add(n.id);
    }
    final newReminders = [for (final r in reminders) if (!reminderIds.contains(r.id)) r];
    final newHabits = [for (final h in habits) if (!habitIds.contains(h.id)) h];
    final newMeetings = [
      for (final m in archivedMeetings)
        if (!m.open && (localMeetings[m.id] == null || m.updatedAt.isAfter(localMeetings[m.id]!.updatedAt))) m,
    ];

    app.applyRemote(RemoteBatch(
      lists: newLists,
      tasks: newTasks,
      notes: newNotes,
      reminders: newReminders,
      habits: newHabits,
      inkChanged: inkChanged,
    ));
    meetings.applyRemote(newMeetings, const {});
    await app.flush();
    await meetings.flush();
    return {
      'lists': newLists.length,
      'tasks': newTasks.length,
      'notes': newNotes.length,
      'reminders': newReminders.length,
      'habits': newHabits.length,
      'meetings': newMeetings.length,
    };
  }

  static T? _tryParse<T>(Map<String, Object?> j, T Function(Map<String, Object?>) f) {
    try {
      return f(j);
    } catch (e) {
      debugPrint('Archived item skipped: ${e.runtimeType}');
      return null;
    }
  }
}
