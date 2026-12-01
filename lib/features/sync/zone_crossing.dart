import 'record_index.dart';
import 'seen_moves.dart';
import 'sync_record.dart';
import 'sync_saved_state.dart';
import 'zone_ref.dart';

/// What a live record in another zone than its record here does: moves it
/// (merged with unsent edits here), waits for the tombstone of the move
/// (parked: never merged, applied or sent back), or moves it taken as it
/// came ([Crossing.take]: unsent edits here are not merged into it, they
/// go to the conflict log).
enum Crossing { move, wait, take }

/// Whether the live record [r] moves [entry], its record here, to the zone
/// it came in (fifth final fix wave F1, final fix F1). Others in a shared
/// zone are not trusted. Between two zones of this user that nobody else
/// can write to it moves at once. Otherwise it moves only once the
/// tombstone in the zone it is in here was seen: in [dropped] (this batch's
/// tombstones by record key and zone), or seen earlier and not older than
/// the version here. That is a move by this account's other device; out of
/// a zone nobody else sees into one others see, it is taken as it came
/// ([Crossing.take]), so nothing unshared goes there. Without the tombstone
/// it waits ([Crossing.wait]). [listShared] tells whether this user shares
/// their own list; null when that is not known (the share documents could
/// not be read): such a list counts as shared for waiting and as unshared
/// for taking.
Crossing crossingOf(
  SyncRecord r,
  IndexEntry? entry,
  Map<String, Set<ZoneRef>> dropped,
  SyncSavedState saved,
  bool? Function(String listId) listShared,
) {
  if (r.deleted || entry == null || entry.deleted || entry.zone == r.zone) return Crossing.move;
  bool open(ZoneRef z, {required bool unknown}) {
    final listId = z.localListId;
    return z.isShared || (listId != null && (listShared(listId) ?? unknown));
  }

  final from = entry.zone, to = r.zone;
  if (!open(from, unknown: true) && !open(to, unknown: true)) return Crossing.move;
  final key = recordKey(r.type, r.id);
  final movedAt = saved.movedAt(key, from);
  final seen =
      (dropped[key]?.contains(from) ?? false) || (movedAt != null && !movedAt.isBefore(entry.updatedAt));
  if (!seen) return Crossing.wait;
  return open(to, unknown: true) && !open(from, unknown: false) ? Crossing.take : Crossing.move;
}
