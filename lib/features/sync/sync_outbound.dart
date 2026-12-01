import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../models/ink.dart';
import '../../state/app_controller.dart';
import '../meetings/meetings_controller.dart';
import 'record_codec.dart';
import 'record_index.dart';
import 'seen_moves.dart';
import 'snapshot.dart';
import 'sync_bridge.dart';
import 'sync_files.dart';
import 'sync_record.dart';
import 'sync_saved_state.dart';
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
  SyncOutbox({
    required this.app,
    required this.meetings,
    required this.bridge,
    required this.index,
    required this.saved,
    required this.clock,
  });

  final AppController app;
  final MeetingsController meetings;
  final SyncBridge bridge;
  final RecordIndex index;

  /// Keeps the zones records left ([SyncSavedState.left]).
  final SyncSavedState saved;
  final DateTime Function() clock;

  static const batchSize = 200;

  final Set<String> _queued = {};

  /// Records that left a zone, with the zone they left: a tombstone goes
  /// there once the record is sent to its new zone, so everyone who sees
  /// that zone (the people a list is shared with) loses the copy.
  final Map<String, ZoneRef> _moves = {};

  /// Tombstones to send again (a copy came back into a zone left here).
  final Map<String, ZoneRef> _retombstone = {};

  /// Record types not scanned: their local document could not be read.
  Set<RecordType> excluded = const {};

  /// Lists are not scanned (so none is taken for a deletion) and not sent
  /// while the lists come back from iCloud after an unreadable lists
  /// document (fourth final fix wave F1).
  bool holdLists = false;

  Set<RecordType> get _skipped => holdLists ? {...excluded, RecordType.list} : excluded;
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
    var only = all
        ? null
        : {
            for (final MapEntry(key: slice, value: type) in sliceTypes.entries)
              if (revs[slice] != _seen[slice]) type,
            if (_meetingsChanged) RecordType.meeting,
          };
    final skipped = _skipped;
    if (skipped.isNotEmpty) only = (only ?? RecordType.values.toSet()).difference(skipped);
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

  bool _unreadableForgotten = false;

  /// Leaves the records of [slices] (their local document could not be
  /// read) out of every scan, where their empty slice would read as
  /// deletions, and has the index forget them once, so a later launch does
  /// not take them for deletions either. iCloud keeps them.
  ///
  /// Unreadable lists are different: they were rebuilt at load (placeholders
  /// that never go to iCloud) and the document written again, so the next
  /// launch is a normal one. This session only receives list records: lists
  /// are left out of the scans and the index keeps them. Tasks are scanned
  /// as usual; none was moved (third final fix wave F1).
  void skipUnreadable(Set<Slice> slices) {
    final forget = {
      for (final s in slices)
        if (s != Slice.lists) ?sliceTypes[s],
    };
    excluded = {
      ...forget,
      if (slices.contains(Slice.lists)) RecordType.list,
    };
    if (forget.isEmpty || _unreadableForgotten) return;
    _unreadableForgotten = true;
    index.forgetTypes(forget);
    unawaited(saveIndex(index));
  }

  /// Queues [keys] to go out with the next [send].
  void queue(Iterable<String> keys) => _queued.addAll(keys);

  /// Queues a tombstone for [key] in [zone], a zone this device moved the
  /// record out of, where a copy came back.
  void queueTombstone(String key, ZoneRef zone) => _retombstone[key] = zone;

  /// Pushes the queued records and [extra], sends tombstones to the zones
  /// records left and saves the index. Returns the keys the bridge did not
  /// take; they are for the caller to retry.
  Future<Set<String>> send({Iterable<String> extra = const []}) async {
    final keys = {..._queued, ...extra};
    // Records of a type left out of the scans wait (in the retry set).
    final skipped = _skipped;
    final held = {
      for (final k in keys)
        if (skipped.contains(splitRecordKey(k)?.type)) k,
    };
    keys.removeAll(held);
    final moves = Map.of(_moves);
    final again = Map.of(_retombstone);
    _queued.clear();
    _moves.clear();
    _retombstone.clear();
    if (keys.isEmpty && moves.isEmpty && again.isEmpty) return held;

    final types = {for (final k in keys) ?splitRecordKey(k)?.type};
    final snap = snapshotAll(app, meetings, types);
    final out = <(String, SyncRecord)>[];
    for (final key in keys) {
      final r = await _recordFor(key, snap);
      if (r != null) out.add((key, r));
    }

    final failed = <String>{...held};
    for (var i = 0; i < out.length; i += batchSize) {
      final chunk = out.sublist(i, i + batchSize > out.length ? out.length : i + batchSize);
      try {
        await bridge.push([for (final (_, r) in chunk) r]);
      } catch (e) {
        debugPrint('Sync push failed: ${e.runtimeType}');
        failed.addAll([for (final (k, _) in chunk) k]);
      }
    }

    // A record sent to a zone it had left is back there.
    for (final (key, r) in out) {
      if (!r.deleted) _unleave(key, r.zone);
    }

    final stamp = clock().toUtc();
    final tombstones = <String, SyncRecord>{};
    for (final MapEntry(:key, value: old) in {...moves, ...again}.entries) {
      final k = splitRecordKey(key);
      final now = index[key];
      // Moved back, or gone since: nothing to mark in the old zone.
      if (k == null || now == null || now.deleted || now.zone == old) continue;
      tombstones[key] = tombstoneRecord(k.type, k.id, IndexEntry(fp: now.fp, updatedAt: stamp, zone: old, deleted: true));
    }
    if (tombstones.isNotEmpty) {
      try {
        await bridge.push(tombstones.values.toList());
        for (final MapEntry(:key, value: t) in tombstones.entries) {
          (saved.left[key] ??= {})[t.zone.toString()] = stamp.millisecondsSinceEpoch;
        }
      } catch (e) {
        debugPrint('Sync tombstones for moved records not sent: ${e.runtimeType}');
        for (final MapEntry(:key, value: t) in tombstones.entries) {
          _moves.putIfAbsent(key, () => t.zone);
        }
      }
    }
    await saveIndex(index);
    return failed;
  }

  void _unleave(String key, ZoneRef zone) {
    final zones = saved.left[key];
    if (zones == null || zones.remove(zone.toString()) == null) return;
    if (zones.isEmpty) saved.left.remove(key);
  }

  /// The record [key] as iCloud gets it: the app's version, a tombstone, or
  /// null when there is nothing to send. A list that left a shared zone is
  /// never sent as deleted: leaving a share is not deleting the owner's list.
  Future<SyncRecord?> _recordFor(String key, Map<String, SnapshotItem> snap) async {
    final k = splitRecordKey(key);
    final entry = index[key];
    if (k == null || entry == null) return null;
    final item = snap[key];
    // A placeholder list never goes: iCloud's real record wins.
    if (item != null && item.placeholder) return null;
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
    // The tombstones left in zones records moved out of. One whose record
    // is back in that zone is not erased: the zone holds the record again.
    final leftGone = <(String, String)>[];
    for (final MapEntry(:key, value: zones) in saved.left.entries) {
      final k = splitRecordKey(key);
      final e = index[key];
      for (final MapEntry(key: name, value: at) in zones.entries) {
        if (!DateTime.fromMillisecondsSinceEpoch(at, isUtc: true).isBefore(cutoff)) continue;
        leftGone.add((key, name));
        final zone = ZoneRef.parse(name);
        if (k == null || zone == null || (e != null && !e.deleted && e.zone == zone)) continue;
        if (k.type == RecordType.list) continue;
        refs.add((type: k.type, id: k.id, zone: zone));
      }
    }
    if (refs.isNotEmpty) {
      try {
        await bridge.erase(refs);
      } catch (e) {
        debugPrint('Sync tombstones not erased: ${e.runtimeType}');
        return false;
      }
    }
    for (final (key, name) in leftGone) {
      saved.left[key]?.remove(name);
      if (saved.left[key]?.isEmpty ?? false) saved.left.remove(key);
    }
    // Moves seen from other devices are only remembered for as long.
    saved.forgetMovesBefore(cutoff);
    index.purge();
    await saveIndex(index);
    await saved.save();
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
