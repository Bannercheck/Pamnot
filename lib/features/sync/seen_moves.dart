import 'sync_record.dart';
import 'sync_saved_state.dart';
import 'zone_ref.dart';

/// Where each record of [records] lives after the batch: its live version
/// with the latest time. A record moved to another zone comes as a live
/// record there and a tombstone in the zone it left, in either order. A
/// live version [refused] (it will not be applied) is left out, so a stale
/// copy never hides a real tombstone (third final fix wave F3).
Map<String, SyncRecord> latestLive(Iterable<SyncRecord> records, {bool Function(SyncRecord r)? refused}) {
  final live = <String, SyncRecord>{};
  for (final r in records) {
    if (r.deleted || (refused?.call(r) ?? false)) continue;
    final key = recordKey(r.type, r.id);
    if (live[key] case final seen? when seen.updatedAt.isAfter(r.updatedAt)) continue;
    live[key] = r;
  }
  return live;
}

/// The moves this device saw other devices of this account make
/// ([SyncSavedState.seenLeft]).
extension SeenMoves on SyncSavedState {
  /// Notes that [tombstone]'s record left its zone for another one.
  void sawLeave(String key, SyncRecord tombstone) {
    final zones = seenLeft[key] ??= {};
    final at = tombstone.updatedAt.millisecondsSinceEpoch;
    final name = tombstone.zone.toString();
    if ((zones[name] ?? 0) < at) zones[name] = at;
  }

  /// When another device moved [key] out of [zone]; null when none did.
  DateTime? movedAt(String key, ZoneRef zone) {
    final at = seenLeft[key]?[zone.toString()];
    return at == null ? null : DateTime.fromMillisecondsSinceEpoch(at, isUtc: true);
  }

  /// Forgets the moves made before [cutoff].
  void forgetMovesBefore(DateTime cutoff) {
    final limit = cutoff.millisecondsSinceEpoch;
    seenLeft.removeWhere((_, zones) {
      zones.removeWhere((_, at) => at < limit);
      return zones.isEmpty;
    });
  }
}
