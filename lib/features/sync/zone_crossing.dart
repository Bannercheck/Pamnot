import 'record_index.dart';
import 'seen_moves.dart';
import 'sync_record.dart';
import 'sync_saved_state.dart';
import 'zone_ref.dart';

/// What a live record in another zone than its record here does: moves it,
/// waits for the tombstone of the move (parked), or is refused (kept as a
/// conflict copy, never merged, nothing sent back).
enum Crossing { move, wait, refuse }

/// Whether the live record [r] moves [entry], its record here, to the zone
/// it came in (fifth final fix wave F1). Others in a shared zone are not
/// trusted. Between two zones of this user that nobody else can write to it
/// moves at once. Otherwise it moves only once the tombstone in the zone it
/// is in here was seen: in [dropped] (this batch's tombstones by record key
/// and zone), or seen earlier and not older than the version here. That is
/// a move by this account's other device. Without it, a record from a zone
/// others write to never takes a record of an unshared zone here
/// ([Crossing.refuse]); anything else waits. [listShared] tells whether
/// this user shares their own list.
Crossing crossingOf(
  SyncRecord r,
  IndexEntry? entry,
  Map<String, Set<ZoneRef>> dropped,
  SyncSavedState saved,
  bool Function(String listId) listShared,
) {
  if (r.deleted || entry == null || entry.deleted || entry.zone == r.zone) return Crossing.move;
  bool open(ZoneRef z) {
    final listId = z.localListId;
    return z.isShared || (listId != null && listShared(listId));
  }

  final from = entry.zone, to = r.zone;
  if (!open(from) && !open(to)) return Crossing.move;
  final key = recordKey(r.type, r.id);
  if (dropped[key]?.contains(from) ?? false) return Crossing.move;
  if (saved.movedAt(key, from) case final at? when !at.isBefore(entry.updatedAt)) return Crossing.move;
  return open(to) && !open(from) ? Crossing.refuse : Crossing.wait;
}
