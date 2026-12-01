import '../../models/task.dart';
import 'record_index.dart';
import 'sync_record.dart';
import 'zone_ref.dart';

/// Which version a merge kept: one side whole, or a blend of both.
enum MergeWinner { local, remote, merged }

class MergeResult {
  const MergeResult({required this.record, required this.winner, this.loser});

  /// The version both devices end up with.
  final SyncRecord record;
  final MergeWinner winner;

  /// The local version, when content it held is missing from [record];
  /// the caller keeps it in the conflict log.
  final SyncRecord? loser;
}

/// Resolves a record changed on this device ([local]) and on another
/// ([remote]).
///
/// The later `updatedAt` wins the whole record; on a tie the remote version
/// wins. A tombstone is a write like any other. When neither side of a task
/// is deleted, the winner's fields are kept but completion and subtasks are
/// merged from both sides; a result that differs from the winner is dated
/// one millisecond past both versions so it is sent again.
MergeResult mergeRecords(SyncRecord local, SyncRecord remote) {
  final localWins = local.updatedAt.isAfter(remote.updatedAt);
  final winner = localWins ? local : remote;
  final other = localWins ? remote : local;

  var record = winner;
  var kind = localWins ? MergeWinner.local : MergeWinner.remote;
  if (winner.type == RecordType.task && !winner.deleted && !other.deleted) {
    final merged = _mergeTask(winner, other);
    if (merged != null) {
      record = merged;
      kind = MergeWinner.merged;
    }
  }

  return MergeResult(record: record, winner: kind, loser: _lostLocal(local, record, localWins));
}

/// Whether two record payloads hold the same content.
bool samePayload(Map<String, Object?> a, Map<String, Object?> b) => _deepEquals(a, b);

/// [local] when the result drops content it held; null otherwise.
SyncRecord? _lostLocal(SyncRecord local, SyncRecord result, bool localWins) {
  // The local version is the base of the result: nothing of it is lost.
  if (localWins) return null;
  // A tombstone holds no content; an untouched ready-made list holds only
  // seed content every device has.
  if (local.deleted || local.updatedAt.isAtSameMomentAs(RecordIndex.pristineTime)) return null;
  if (result.deleted) return local;
  if (_deepEquals(local.payload, result.payload)) return null;
  if (local.type == RecordType.task && _taskContained(local.payload, result.payload)) return null;
  return local;
}

/// Task payload fields [_mergeTask] blends from both sides.
const _mergedTaskKeys = {'done', 'completedAt', 'completedBy', 'reopenedAt', 'subtasks'};

/// Whether the task in [result] still holds everything [local] did: every
/// unmerged field is equal, a local completion stays done and every local
/// subtask is present with its title (and done when it was done locally).
/// Subtask order is not content.
bool _taskContained(Map<String, Object?> local, Map<String, Object?> result) {
  final TaskItem l, r;
  try {
    l = TaskItem.fromJson(local);
    r = TaskItem.fromJson(result);
  } catch (_) {
    return false;
  }
  Map<String, Object?> unmerged(Map<String, Object?> p) => {
    for (final e in p.entries)
      if (!_mergedTaskKeys.contains(e.key)) e.key: e.value,
  };
  if (!_deepEquals(unmerged(local), unmerged(result))) return false;
  if (l.done && !r.done) return false;
  final byId = {for (final s in r.subtasks) s.id: s};
  for (final s in l.subtasks) {
    final kept = byId[s.id];
    if (kept == null || kept.title != s.title || (s.done && !kept.done)) return false;
  }
  return true;
}

/// The winner with completion and subtasks merged from [other]; null when
/// the merge changes nothing or a payload cannot be read.
SyncRecord? _mergeTask(SyncRecord winner, SyncRecord other) {
  final TaskItem w, o;
  try {
    w = TaskItem.fromJson(winner.payload);
    o = TaskItem.fromJson(other.payload);
  } catch (_) {
    return null;
  }

  // Completion: the latest completion holds unless a later reopen undid it.
  // A done task without a completion date (older data) counts as completed
  // at its record's write time.
  final completions = [
    if (w.done) (at: w.completedAt ?? winner.updatedAt, side: w),
    if (o.done) (at: o.completedAt ?? other.updatedAt, side: o),
  ];
  final latest = completions.isEmpty ? null : completions.reduce((a, b) => b.at.isAfter(a.at) ? b : a);
  final reopenedAt = _later(w.reopenedAt, o.reopenedAt);
  final done = latest != null && (reopenedAt == null || !latest.at.isBefore(reopenedAt));
  final completedAt = done ? latest.side.completedAt : null;
  final completedBy = done ? latest.side.completedBy : null;

  // Subtasks: matched by id in the winner's order, the other side's extras
  // appended; a subtask done on either side is done.
  final otherDone = {
    for (final s in o.subtasks)
      if (s.done) s.id,
  };
  final winnerIds = {for (final s in w.subtasks) s.id};
  final subtasks = [
    for (final s in w.subtasks) s.done || !otherDone.contains(s.id) ? s : s.copyWith(done: true),
    for (final s in o.subtasks)
      if (!winnerIds.contains(s.id)) s,
  ];

  final unchanged =
      done == w.done &&
      completedAt == w.completedAt &&
      completedBy == w.completedBy &&
      reopenedAt == w.reopenedAt &&
      _sameSubtasks(subtasks, w.subtasks);
  if (unchanged) return null;

  // Built on the winner's payload so fields this version does not know
  // survive the round trip.
  final m = w
      .copyWith(
        done: done,
        completedAt: () => completedAt,
        completedBy: () => completedBy,
        reopenedAt: () => reopenedAt,
        subtasks: subtasks,
      )
      .toJson();
  final payload = Map<String, Object?>.of(winner.payload);
  for (final key in const ['done', 'completedAt', 'completedBy', 'reopenedAt', 'subtasks']) {
    if (m.containsKey(key)) {
      payload[key] = m[key];
    } else {
      payload.remove(key);
    }
  }

  final newest = winner.updatedAt.isAfter(other.updatedAt) ? winner.updatedAt : other.updatedAt;
  return SyncRecord(
    type: winner.type,
    id: winner.id,
    zone: winner.zone,
    updatedAt: newest.add(const Duration(milliseconds: 1)),
    payload: payload,
    assetPath: winner.assetPath,
  );
}

DateTime? _later(DateTime? a, DateTime? b) {
  if (a == null) return b;
  if (b == null) return a;
  return b.isAfter(a) ? b : a;
}

bool _sameSubtasks(List<SubTask> a, List<SubTask> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i].id != b[i].id || a[i].title != b[i].title || a[i].done != b[i].done) return false;
  }
  return true;
}

/// Structural equality of decoded JSON values.
bool _deepEquals(Object? a, Object? b) {
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (!b.containsKey(e.key) || !_deepEquals(e.value, b[e.key])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_deepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}
