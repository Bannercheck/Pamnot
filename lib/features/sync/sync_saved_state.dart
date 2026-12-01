import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../data/store.dart';

/// What sync keeps across launches, under [storeKey]: the iCloud user it
/// last synced with, the records to send again, whether everything is to be
/// sent on the next start, the zones records left, whether iCloud's copy was
/// deleted from another device, and the records waiting for their list.
/// Only [parked] holds user text (records exactly as iCloud sent them; this
/// device keeps the same text in its own documents once they are applied).
class SyncSavedState {
  SyncSavedState(this.store);

  final KeyValueStore store;

  static const storeKey = 'sync_state';

  /// The user record name of the account synced with; '' when none yet.
  String me = '';

  /// Records the bridge refused or did not take; sent again next round.
  final Set<String> retry = {};

  /// Everything dirty is sent on the next start (after "Delete iCloud data"
  /// or when this device's data goes up to a new account).
  bool resendAll = false;

  /// This device once took everything iCloud had (the inbox ran empty).
  /// Changes that arrive before that are the existing data, not news.
  bool caughtUp = false;

  /// Shared zones (by [ZoneRef.toString]) whose first download is still
  /// coming (a share accepted since the last full fetch): what arrives in
  /// them is the existing list, not news.
  final Set<String> catchingUp = {};

  /// The private zones of this account were deleted in iCloud from another
  /// device: sync was turned off here and Settings says so until it is
  /// turned back on.
  bool cloudRemoved = false;

  /// For a record this device moved to another zone: the zones it left (by
  /// [ZoneRef.toString]) with when, in UTC milliseconds. A tombstone stays
  /// in each such zone until it is erased after the tombstone period.
  final Map<String, Map<String, int>> left = {};

  /// For a record another device of this account moved to another zone:
  /// the zones it left (by [ZoneRef.toString]) with the time of the
  /// tombstone that said so, in UTC milliseconds. A copy that comes back
  /// into such a zone with an older time is someone's edit made before they
  /// saw the move: it is kept as a conflict copy, not taken.
  final Map<String, Map<String, int>> seenLeft = {};

  /// Incoming records (channel form) whose list is not on this device yet;
  /// applied once the list arrives.
  final List<Map<String, Object?>> parked = [];

  String? _written;

  /// Reads the document; a missing or unreadable one leaves the defaults.
  Future<void> load() async {
    final doc = await store.read(storeKey);
    if (doc == null) return;
    try {
      final j = jsonDecode(doc);
      if (j is! Map) return;
      if (j['me'] case final String v) me = v;
      if (j['retry'] case final List<Object?> keys) retry.addAll(keys.whereType<String>());
      resendAll = j['resendAll'] == true;
      cloudRemoved = j['cloudRemoved'] == true;
      caughtUp = j['caughtUp'] == true;
      if (j['catchingUp'] case final List<Object?> zones) catchingUp.addAll(zones.whereType<String>());
      _readZoneTimes(j['left'], left);
      _readZoneTimes(j['seenLeft'], seenLeft);
      if (j['parked'] case final List<Object?> wires) {
        parked.addAll([
          for (final w in wires)
            if (w is Map)
              {
                for (final e in w.entries)
                  if (e.key is String) e.key as String: e.value,
              },
        ]);
      }
      _written = doc;
    } on FormatException {
      debugPrint('Sync state unreadable; starting afresh');
    }
  }

  static void _readZoneTimes(Object? raw, Map<String, Map<String, int>> into) {
    if (raw is! Map) return;
    for (final MapEntry(:key, :value) in raw.entries) {
      if (key is! String || value is! Map) continue;
      final zones = {
        for (final z in value.entries)
          if (z.key is String && z.value is int) z.key as String: z.value as int,
      };
      if (zones.isNotEmpty) into[key] = zones;
    }
  }

  /// Writes the document when it changed. A failed write is logged; the
  /// next save tries again.
  Future<void> save() async {
    final doc = jsonEncode({
      'v': 1,
      'me': me,
      'retry': retry.toList(),
      'resendAll': resendAll,
      if (cloudRemoved) 'cloudRemoved': true,
      if (caughtUp) 'caughtUp': true,
      if (catchingUp.isNotEmpty) 'catchingUp': catchingUp.toList(),
      if (left.isNotEmpty) 'left': left,
      if (seenLeft.isNotEmpty) 'seenLeft': seenLeft,
      if (parked.isNotEmpty) 'parked': parked,
    });
    if (doc == _written) return;
    try {
      await store.write(storeKey, doc);
      _written = doc;
    } catch (e) {
      debugPrint('Sync state not saved: ${e.runtimeType}');
    }
  }
}
