import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../data/store.dart';
import 'zone_ref.dart';

/// The losing version of a record changed on two devices at once.
class ConflictCopy {
  const ConflictCopy({
    required this.key,
    required this.type,
    required this.at,
    required this.localUpdatedAt,
    required this.remoteUpdatedAt,
    required this.payload,
  });

  /// [recordKey] of the record.
  final String key;
  final RecordType type;

  /// When the conflict was resolved.
  final DateTime at;
  final DateTime localUpdatedAt, remoteUpdatedAt;

  /// The losing version's JSON.
  final Map<String, Object?> payload;

  Map<String, Object?> toJson() => {
    'key': key,
    'type': type.name,
    'at': at.toUtc().toIso8601String(),
    'localUpdatedAt': localUpdatedAt.toUtc().toIso8601String(),
    'remoteUpdatedAt': remoteUpdatedAt.toUtc().toIso8601String(),
    'payload': payload,
  };

  /// Null when [j] is not a well-formed copy.
  static ConflictCopy? fromJson(Object? j) {
    if (j is! Map) return null;
    final key = j['key'], type = _types[j['type']], payload = j['payload'];
    final at = _date(j['at']), local = _date(j['localUpdatedAt']), remote = _date(j['remoteUpdatedAt']);
    if (key is! String || type == null || payload is! Map || at == null || local == null || remote == null) {
      return null;
    }
    return ConflictCopy(
      key: key,
      type: type,
      at: at,
      localUpdatedAt: local,
      remoteUpdatedAt: remote,
      payload: payload.cast<String, Object?>(),
    );
  }

  static final _types = {for (final t in RecordType.values) t.name: t};

  static DateTime? _date(Object? v) => v is String ? DateTime.tryParse(v) : null;
}

/// The last [limit] conflict copies, kept on this device only under
/// [storeKey]; never synced.
/// A document that cannot be read counts as an empty log.
class ConflictLog extends ChangeNotifier {
  ConflictLog(this.store);

  final KeyValueStore store;

  static const storeKey = 'sync_conflicts';
  static const limit = 50;

  final List<ConflictCopy> _copies = [];

  Future<void> load() async {
    _copies
      ..clear()
      ..addAll(_decode(await store.read(storeKey)));
    notifyListeners();
  }

  /// Newest first.
  UnmodifiableListView<ConflictCopy> get copies => UnmodifiableListView(_copies);

  /// Adds [c]; past [limit] the oldest copy is dropped.
  Future<void> add(ConflictCopy c) async {
    _copies.insert(0, c);
    if (_copies.length > limit) _copies.removeRange(limit, _copies.length);
    notifyListeners();
    await store.write(storeKey, jsonEncode([for (final c in _copies) c.toJson()]));
  }

  Future<void> clear() async {
    _copies.clear();
    notifyListeners();
    await store.delete(storeKey);
  }

  static List<ConflictCopy> _decode(String? doc) {
    if (doc == null) return const [];
    final Object? list;
    try {
      list = jsonDecode(doc);
    } on FormatException {
      return const [];
    }
    if (list is! List) return const [];
    return [
      for (final j in list.take(limit))
        ?ConflictCopy.fromJson(j),
    ];
  }
}
