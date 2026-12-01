import 'package:flutter/foundation.dart';

import '../../models/ink.dart';
import '../../state/app_controller.dart';
import '../meetings/meetings_controller.dart';
import 'record_codec.dart';
import 'record_index.dart';
import 'snapshot.dart';
import 'sync_bridge.dart';
import 'sync_files.dart';
import 'sync_record.dart';
import 'zone_ref.dart';

final _types = {for (final t in RecordType.values) t.name: t};

/// The type and id in a [recordKey]; null when [key] is not one. The id may
/// hold `:` itself (`list:shared:<owner>:<id>`).
({RecordType type, String id})? splitRecordKey(String key) {
  final colon = key.indexOf(':');
  if (colon <= 0 || colon == key.length - 1) return null;
  final type = _types[key.substring(0, colon)];
  return type == null ? null : (type: type, id: key.substring(colon + 1));
}

/// The record type each synced slice of the app holds.
const sliceTypes = {
  Slice.lists: RecordType.list,
  Slice.tasks: RecordType.task,
  Slice.notes: RecordType.note,
  Slice.reminders: RecordType.reminder,
  Slice.habits: RecordType.habit,
};

/// Every synced record of [app] and [meetings], or only those of [only].
Map<String, SnapshotItem> snapshotAll(AppController app, MeetingsController meetings, Set<RecordType>? only) => {
  ...snapshotApp(app, only: only),
  if (only == null || only.contains(RecordType.meeting)) ...snapshotMeetings(meetings.meetings),
};

/// Completes once every note's ink is in memory. Before that a note with ink
/// looks inkless, and a scan would send it so.
Future<void> inkReady(AppController app) => Future.wait([for (final n in app.notes) app.ensureInk(n.id)]);

/// Finds what changed on this device and hands it to the bridge.
///
/// [collect] is synchronous: it scans the slices whose revision changed and
/// queues the changed and deleted records. [send] builds the queued records
/// from the app as it is then and pushes them in batches of [batchSize].
class SyncOutbox {
  SyncOutbox({required this.app, required this.meetings, required this.bridge, required this.index});

  final AppController app;
  final MeetingsController meetings;
  final SyncBridge bridge;
  final RecordIndex index;

  static const batchSize = 200;

  final Set<String> _queued = {};

  /// Records that left a zone, with the zone they left: the copy there is
  /// erased once the record is sent to its new zone.
  final Map<String, ZoneRef> _moves = {};
  Map<Slice, int> _seen = const {};
  bool _meetingsChanged = true;

  /// The meetings changed since the last [collect].
  void meetingsChanged() => _meetingsChanged = true;

  /// Whether a slice changed since the last [collect].
  bool get hasChanges => _meetingsChanged || !mapEquals(_seen, app.revisions);

  /// Scans what changed since the last call, or everything when [all], and
  /// queues it for [send].
  void collect({bool all = false}) {
    final revs = app.revisions;
    final only = all
        ? null
        : {
            for (final MapEntry(key: slice, value: type) in sliceTypes.entries)
              if (revs[slice] != _seen[slice]) type,
            if (_meetingsChanged) RecordType.meeting,
          };
    _seen = revs;
    _meetingsChanged = false;
    if (only != null && only.isEmpty) return;
    final diff = index.scan(snapshotAll(app, meetings, only), only: only);
    _queued
      ..addAll(diff.changed)
      ..addAll(diff.deleted);
    for (final MapEntry(:key, value: zone) in diff.movedFrom.entries) {
      // Moved twice before it was sent: iCloud still has the first zone.
      _moves.putIfAbsent(key, () => zone);
    }
  }

  /// Queues [keys] to go out with the next [send].
  void queue(Iterable<String> keys) => _queued.addAll(keys);

  /// Pushes the queued records and [extra], erases the copies left in old
  /// zones and saves the index. Returns the keys the bridge did not take;
  /// they are for the caller to retry.
  Future<Set<String>> send({Iterable<String> extra = const []}) async {
    final keys = {..._queued, ...extra};
    final moves = Map.of(_moves);
    _queued.clear();
    _moves.clear();
    if (keys.isEmpty && moves.isEmpty) return {};

    final types = {for (final k in keys) ?splitRecordKey(k)?.type};
    final snap = snapshotAll(app, meetings, types);
    final out = <(String, SyncRecord)>[];
    for (final key in keys) {
      final r = await _recordFor(key, snap);
      if (r != null) out.add((key, r));
    }

    final failed = <String>{};
    for (var i = 0; i < out.length; i += batchSize) {
      final chunk = out.sublist(i, i + batchSize > out.length ? out.length : i + batchSize);
      try {
        await bridge.push([for (final (_, r) in chunk) r]);
      } catch (e) {
        debugPrint('Sync push failed: ${e.runtimeType}');
        failed.addAll([for (final (k, _) in chunk) k]);
      }
    }

    final refs = <RecordRef>[];
    for (final MapEntry(:key, value: old) in moves.entries) {
      final k = splitRecordKey(key);
      final now = index[key];
      // Moved back, or gone since: nothing to erase in the old zone.
      if (k == null || now == null || now.deleted || now.zone == old) continue;
      refs.add((type: k.type, id: k.id, zone: old));
    }
    if (refs.isNotEmpty) {
      try {
        await bridge.erase(refs);
      } catch (e) {
        debugPrint('Sync erase failed: ${e.runtimeType}');
        for (final MapEntry(:key, :value) in moves.entries) {
          _moves.putIfAbsent(key, () => value);
        }
      }
    }
    await saveIndex(index);
    return failed;
  }

  /// The record [key] as iCloud gets it: the app's version, a tombstone, or
  /// null when there is nothing to send. A list that left a shared zone is
  /// never sent as deleted: leaving a share is not deleting the owner's list.
  Future<SyncRecord?> _recordFor(String key, Map<String, SnapshotItem> snap) async {
    final k = splitRecordKey(key);
    final entry = index[key];
    if (k == null || entry == null) return null;
    final item = snap[key];
    if (item == null) {
      if (!entry.deleted || (k.type == RecordType.list && entry.zone.isShared)) return null;
      return tombstoneRecord(k.type, k.id, entry);
    }
    final asset = k.type == RecordType.note ? await _inkAsset(k.id) : null;
    return encodeRecord(k.type, k.id, item, entry, assetPath: asset);
  }

  /// Erases the tombstones older than [RecordIndex.tombstoneDays] at [now]
  /// from iCloud, then drops them from the index. When the erase fails
  /// they stay for the next try; returns whether they went.
  Future<bool> purge(DateTime now) async {
    final cutoff = now.toUtc().subtract(const Duration(days: RecordIndex.tombstoneDays));
    final refs = <RecordRef>[];
    for (final key in index.keys) {
      final e = index[key]!;
      final k = splitRecordKey(key);
      if (!e.deleted || !e.updatedAt.isBefore(cutoff) || k == null) continue;
      // A shared list is only ever left, never erased from its owner.
      if (k.type == RecordType.list && e.zone.isShared) continue;
      final t = tombstoneRecord(k.type, k.id, e);
      refs.add((type: t.type, id: t.id, zone: t.zone));
    }
    if (refs.isNotEmpty) {
      try {
        await bridge.erase(refs);
      } catch (e) {
        debugPrint('Sync tombstones not erased: ${e.runtimeType}');
        return false;
      }
    }
    index.purge();
    await saveIndex(index);
    return true;
  }

  Future<String?> _inkAsset(String noteId) async {
    await app.ensureInk(noteId);
    for (final n in app.notes) {
      if (n.id == noteId) return n.ink.isEmpty ? null : writeInkTemp(noteId, InkCodec.encode(n.ink));
    }
    return null;
  }
}

/// Saves [index]; a failed write is logged and the next save carries it.
Future<void> saveIndex(RecordIndex index) async {
  try {
    await index.save();
  } catch (e) {
    debugPrint('Sync index not saved: ${e.runtimeType}');
  }
}
