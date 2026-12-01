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

/// Whether [zone] is one nobody else sees: this user's own zone outside a
/// list, or of a list known to be unshared ([listShared] is null when that
/// is not known). Only this account's devices write to it, so a live record
/// in it is trusted.
bool zoneClosed(ZoneRef zone, bool? Function(String listId) listShared) {
  final listId = zone.localListId;
  return !zone.isShared && (listId == null || listShared(listId) == false);
}

/// Whether the live record [r] moves [entry], its record here, to the zone
/// it came in (seventh final fix wave F1/F2). Others in a zone they see
/// are not trusted. Into a zone nobody else sees it moves at once, from
/// any zone. Into a zone others see it moves only once the tombstone in
/// the zone it is in here was seen: in [dropped] (this batch's tombstones
/// by record key and zone), or seen earlier and not older than the version
/// here. That is a move by this account's other device; it is taken as it
/// came ([Crossing.take]): nothing here is merged into it, the version here
/// goes to the conflict log. Without the tombstone it waits
/// ([Crossing.wait]). [listShared] tells whether this user shares their
/// own list; null when that is not known (the share documents could not be
/// read): such a list counts as one others see.
Crossing crossingOf(
  SyncRecord r,
  IndexEntry? entry,
  Map<String, Set<ZoneRef>> dropped,
  SyncSavedState saved,
  bool? Function(String listId) listShared,
) {
  if (r.deleted || entry == null || entry.deleted || entry.zone == r.zone) return Crossing.move;
  if (zoneClosed(r.zone, listShared)) return Crossing.move;
  final key = recordKey(r.type, r.id);
  final movedAt = saved.movedAt(key, entry.zone);
  final seen =
      (dropped[key]?.contains(entry.zone) ?? false) || (movedAt != null && !movedAt.isBefore(entry.updatedAt));
  return seen ? Crossing.take : Crossing.wait;
}
