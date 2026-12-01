import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../data/store.dart';

/// What sync keeps across launches, under [storeKey]: the iCloud user it
/// last synced with, the records to send again, and whether everything is
/// to be sent on the next start. Holds no user text.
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
      _written = doc;
    } on FormatException {
      debugPrint('Sync state unreadable; starting afresh');
    }
  }

  /// Writes the document when it changed. A failed write is logged; the
  /// next save tries again.
  Future<void> save() async {
    final doc = jsonEncode({'v': 1, 'me': me, 'retry': retry.toList(), 'resendAll': resendAll});
    if (doc == _written) return;
    try {
      await store.write(storeKey, doc);
      _written = doc;
    } catch (e) {
      debugPrint('Sync state not saved: ${e.runtimeType}');
    }
  }
}
