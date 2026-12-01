import 'package:flutter/foundation.dart';

import '../../models/habit.dart';
import '../../models/ink.dart';
import '../../models/note.dart';
import '../../models/reminder.dart';
import '../../models/task.dart';
import '../../models/task_list.dart';
import '../../state/app_controller.dart';
import '../meetings/meetings_controller.dart';
import 'conflict_log.dart';
import 'merge.dart';
import 'record_codec.dart';
import 'record_index.dart';
import 'remote_batch.dart';
import 'snapshot.dart';
import 'sync_bridge.dart';
import 'sync_files.dart';
import 'sync_outbound.dart';
import 'sync_record.dart';
import 'zone_ref.dart';

/// Above this many payload characters a batch is decoded off the UI isolate.
const isolatePayloadChars = 50000;

/// Above this many characters (about 20 000 points) ink is decoded off the
/// UI isolate: a point is 16 bytes, base64 makes 4 characters of 3 bytes.
const isolateInkChars = 20000 * 16 * 4 ~/ 3;

/// Whether the payloads of [wires] add up to more than [isolatePayloadChars].
bool needsIsolate(List<Map<String, Object?>> wires) {
  var chars = 0;
  for (final w in wires) {
    final p = w['payload'];
    if (p is String && (chars += p.length) > isolatePayloadChars) return true;
  }
  return false;
}

/// [decodeBatch], in a background isolate when [needsIsolate].
Future<Decoded> decodeIncoming(List<Map<String, Object?>> wires, DateTime now) async =>
    needsIsolate(wires) ? compute(_decode, (wires, now)) : decodeBatch(wires, now);

Decoded _decode((List<Map<String, Object?>>, DateTime) args) => decodeBatch(args.$1, args.$2);

/// What applying one batch left for the caller.
class InboundResult {
  const InboundResult({this.repush = const {}, this.removedShared = const [], this.tasksBefore});

  /// Records whose merged or local version iCloud has to get.
  final Set<String> repush;

  /// Shared zones that disappeared, by [ZoneRef.toString].
  final List<String> removedShared;

  /// The tasks before the batch, when it changed tasks or lists.
  final List<TaskItem>? tasksBefore;
}

/// Applies a batch from iCloud: validates it, merges it with what changed
/// here and is not yet sent, and applies the result in one step.
class SyncInbox {
  SyncInbox({
    required this.app,
    required this.meetings,
    required this.index,
    required this.conflicts,
    required this.clock,
  });

  final AppController app;
  final MeetingsController meetings;
  final RecordIndex index;
  final ConflictLog conflicts;
  final DateTime Function() clock;

  /// Applies the records, server versions and removed zones of [batch].
  /// [collectLocal] runs right before the merge, after the last await, so
  /// every local change is in the index when it is compared.
  Future<InboundResult> apply(IncomingBatch batch, {required void Function() collectLocal}) async {
    final wires = [...batch.records, ...batch.conflicts];
    final decoded = wires.isEmpty ? const Decoded([], []) : await decodeIncoming(wires, clock());
    for (final r in decoded.rejected) {
      debugPrint('Sync record rejected: ${r.key} ${r.code}');
    }
    final inks = await _readInks(decoded.records);
    await inkReady(app);
    // Synchronous from here on: nothing changes locally until it is applied.
    collectLocal();

    final zones = {for (final z in batch.removedZones) ?ZoneRef.parse(z)};
    final types = {
      for (final r in decoded.records) r.type,
      if (zones.isNotEmpty) ...{RecordType.list, RecordType.task},
    };
    final snap = snapshotAll(app, meetings, types);
    final apply = <String, SyncRecord>{};
    final repush = <String>{};
    final copies = <ConflictCopy>[];
    for (final r in decoded.records) {
      final key = recordKey(r.type, r.id);
      final entry = index[key];
      final local = entry == null || !entry.dirty ? null : _localRecord(r.type, r.id, snap[key], entry);
      if (local == null) {
        apply[key] = r;
        repush.remove(key);
        continue;
      }
      final m = mergeRecords(local, r);
      if (m.loser case final lost?) {
        copies.add(ConflictCopy(
          key: key,
          type: r.type,
          at: clock().toUtc(),
          localUpdatedAt: lost.updatedAt,
          remoteUpdatedAt: r.updatedAt,
          payload: lost.payload,
        ));
      }
      switch (m.winner) {
        case MergeWinner.local:
          apply.remove(key);
          repush.add(key);
        case MergeWinner.merged:
          apply[key] = m.record;
          repush.add(key);
        case MergeWinner.remote:
          apply[key] = r;
          repush.remove(key);
      }
    }

    final gone = _removeZones(zones, apply, repush);
    final rb = _remoteBatch(apply.values, inks, gone.lists, gone.tasks);
    final removedMeetings = {
      for (final r in apply.values)
        if (r.deleted && r.type == RecordType.meeting) r.id,
    };
    final liveMeetings = toModels(apply.values.where((r) => r.type == RecordType.meeting)).meetings;

    final tasksTouched = rb.tasks.isNotEmpty || rb.removedTasks.isNotEmpty || rb.removedLists.isNotEmpty;
    final before = tasksTouched ? List<TaskItem>.of(app.tasks) : null;
    app.applyRemote(rb);
    meetings.applyRemote(liveMeetings, removedMeetings);
    index.forget(gone.forget);

    final after = snapshotAll(app, meetings, types);
    for (final MapEntry(:key, value: r) in apply.entries) {
      if (r.deleted) {
        index.adopt(key, null, updatedAt: r.updatedAt, deleted: true);
        continue;
      }
      final item = after[key];
      // Not taken as it came (moved by a repair): the next scan sends it.
      if (item == null || item.zone != r.zone) continue;
      index.adopt(key, item, updatedAt: r.updatedAt);
    }
    for (final c in copies) {
      await conflicts.add(c);
    }
    return InboundResult(repush: repush, removedShared: gone.shared, tasksBefore: before);
  }

  /// This device's unsent version of a record, as iCloud would get it.
  SyncRecord? _localRecord(RecordType type, String id, SnapshotItem? item, IndexEntry entry) {
    if (item != null) return encodeRecord(type, id, item, entry);
    return entry.deleted ? tombstoneRecord(type, id, entry) : null;
  }

  /// Lists and tasks of deleted zones. A private list goes with its synced
  /// tasks; an unsent task stays (the app moves it to the first list) and
  /// is sent anew. A shared zone takes everything with it. No tombstone is
  /// left for any of them: the zone is already gone in iCloud.
  ({Set<String> lists, Set<String> tasks, Set<String> forget, List<String> shared}) _removeZones(
    Set<ZoneRef> zones,
    Map<String, SyncRecord> apply,
    Set<String> repush,
  ) {
    final lists = <String>{}, tasks = <String>{}, forget = <String>{};
    final shared = <String>[];
    for (final z in zones) {
      final listId = z.localListId;
      if (listId == null) continue;
      lists.add(listId);
      forget.add(recordKey(RecordType.list, listId));
      for (final t in app.tasks) {
        if (t.listId != listId) continue;
        final key = recordKey(RecordType.task, t.id);
        forget.add(key);
        if (z.isShared || index[key]?.dirty != true) tasks.add(t.id);
      }
      forget.addAll(index.keys.where((k) => index[k]!.zone == z));
      if (z.isShared) shared.add(z.toString());
    }
    apply.removeWhere((_, r) => zones.contains(r.zone));
    repush.removeAll(forget);
    return (lists: lists, tasks: tasks, forget: forget, shared: shared);
  }

  /// A list received through a share is never a ready-made one here, so it
  /// cannot be taken for this user's own list of the same id. It keeps the
  /// place it has here; a new one goes after every list. The owner's place
  /// for it is not this user's.
  List<TaskList> _placeShared(List<TaskList> lists) {
    final here = {for (final l in app.lists) l.id: l.order};
    var next = app.lists.fold(0, (n, l) => l.order >= n ? l.order + 1 : n);
    return [
      for (final l in lists)
        if (!ZoneRef.isSharedListId(l.id))
          l
        else
          TaskList(
            id: l.id,
            name: l.name,
            colorIndex: l.colorIndex,
            icon: l.icon,
            order: here[l.id] ?? next++,
          ),
    ];
  }

  RemoteBatch _remoteBatch(
    Iterable<SyncRecord> records,
    Map<String, List<InkStroke>> inks,
    Set<String> zoneLists,
    Set<String> zoneTasks,
  ) {
    Set<String> removed(RecordType t) => {
      for (final r in records)
        if (r.deleted && r.type == t) r.id,
    };
    final live = records.where((r) => !r.deleted && r.type != RecordType.meeting).toList();
    final models = toModels(live);
    final hasInk = {
      for (final r in live)
        if (r.type == RecordType.note && r.payload['hasInk'] == true) r.id,
    };
    final notes = <Note>[];
    final inkChanged = <String>{};
    for (final n in models.notes) {
      final strokes = inks[n.id];
      if (strokes != null && strokes.isNotEmpty) {
        notes.add(n.copyWith(ink: strokes));
        inkChanged.add(n.id);
      } else {
        // No ink there means none here; ink that could not be read leaves
        // the ink here as it is.
        notes.add(n);
        if (!hasInk.contains(n.id)) inkChanged.add(n.id);
      }
    }
    return RemoteBatch(
      lists: _placeShared(models.lists),
      tasks: List<TaskItem>.of(models.tasks),
      notes: notes,
      reminders: List<Reminder>.of(models.reminders),
      habits: List<Habit>.of(models.habits),
      removedLists: {...removed(RecordType.list), ...zoneLists},
      removedTasks: {...removed(RecordType.task), ...zoneTasks},
      removedNotes: removed(RecordType.note),
      removedReminders: removed(RecordType.reminder),
      removedHabits: removed(RecordType.habit),
      inkChanged: inkChanged,
    );
  }

  /// The ink of every incoming note whose asset could be read and decoded.
  Future<Map<String, List<InkStroke>>> _readInks(List<SyncRecord> records) async {
    final inks = <String, List<InkStroke>>{};
    for (final r in records) {
      final path = r.assetPath;
      if (r.type != RecordType.note || r.deleted || path == null) continue;
      final text = await readAsset(path);
      if (text == null) continue;
      try {
        inks[r.id] = text.length > isolateInkChars ? await compute(InkCodec.decode, text) : InkCodec.decode(text);
      } catch (e) {
        debugPrint('Sync ink for ${r.id} unreadable: ${e.runtimeType}');
      }
    }
    return inks;
  }
}
