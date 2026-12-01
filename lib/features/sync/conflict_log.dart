import 'dart:collection';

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
}

/// The last [limit] conflict copies, kept on this device only under
/// [storeKey]; never synced.
///
/// Skeleton: Task 21 fills it in. Until then it holds nothing.
class ConflictLog extends ChangeNotifier {
  ConflictLog(this.store);

  final KeyValueStore store;

  static const storeKey = 'sync_conflicts';
  static const limit = 50;

  Future<void> load() async {}

  /// Newest first.
  UnmodifiableListView<ConflictCopy> get copies => UnmodifiableListView(const []);

  /// Adds [c]; past [limit] the oldest copy is dropped.
  Future<void> add(ConflictCopy c) async {}

  Future<void> clear() async {}
}
