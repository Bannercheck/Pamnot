import 'sync_record.dart';

/// At most this many records wait for their list ([SyncSavedState.parked]).
const parkedLimit = 2000;

/// A record waits for its list at most this long.
const parkedDays = 30;

/// The wire field that keeps when a record was first parked (UTC ms). The
/// decoder ignores it.
const parkedAtField = 'parkedAt';

/// When each parked wire of [wires] was first parked, by record key.
Map<String, int> parkedSince(List<Map<String, Object?>> wires) => {
  for (final w in wires)
    if (w case {'type': final String type, 'id': final String id, parkedAtField: final int at}) '$type:$id': at,
};

/// The records of [park] to keep waiting, in channel form with their park
/// time ([since], or [now] for a newly parked one), and those that waited
/// too long or do not fit in [parkedLimit] (the earliest parked first).
({List<Map<String, Object?>> keep, List<SyncRecord> expired}) parkRecords(
  Map<String, SyncRecord> park,
  Map<String, int> since,
  DateTime now,
) {
  final stamp = now.toUtc().millisecondsSinceEpoch;
  final cutoff = now.toUtc().subtract(const Duration(days: parkedDays)).millisecondsSinceEpoch;
  final entries = [for (final MapEntry(:key, value: r) in park.entries) (r: r, at: since[key] ?? stamp)];
  // Stable: records parked at the same time keep their order.
  final order = List.generate(entries.length, (i) => i)
    ..sort((a, b) {
      final c = entries[a].at.compareTo(entries[b].at);
      return c != 0 ? c : a.compareTo(b);
    });
  final expired = <SyncRecord>[];
  final keep = <Map<String, Object?>>[];
  final over = entries.length - parkedLimit;
  for (var n = 0; n < order.length; n++) {
    final e = entries[order[n]];
    if (n < over || e.at < cutoff) {
      expired.add(e.r);
    } else {
      keep.add({...e.r.toWire(), parkedAtField: e.at});
    }
  }
  return (keep: keep, expired: expired);
}
