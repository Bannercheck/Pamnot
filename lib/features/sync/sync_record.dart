import 'dart:convert';

import 'zone_ref.dart';

/// One record on its way to iCloud: the envelope the sync bridge carries.
/// [payload] is the model's JSON; a note's ink travels separately as the
/// file at [assetPath].
class SyncRecord {
  const SyncRecord({
    required this.type,
    required this.id,
    required this.zone,
    required this.updatedAt,
    this.deleted = false,
    this.payload = const {},
    this.assetPath,
  });

  final RecordType type;
  final String id;
  final ZoneRef zone;

  /// When the record last changed; sent as UTC milliseconds.
  final DateTime updatedAt;

  /// A tombstone: sent as a record marked deleted.
  final bool deleted;
  final Map<String, Object?> payload;

  /// A note's ink, written to a temporary file; null for every other record.
  final String? assetPath;

  /// [recordKey] of this record, e.g. `task:a1`.
  String get key => recordKey(type, id);

  /// The channel form: `{type, id, zone, updatedAt, deleted, payload, asset?}`
  /// with `updatedAt` in UTC milliseconds and `payload` as a JSON string.
  Map<String, Object?> toWire() => {
    'type': type.name,
    'id': id,
    'zone': zone.toString(),
    'updatedAt': updatedAt.toUtc().millisecondsSinceEpoch,
    'deleted': deleted,
    'payload': jsonEncode(payload),
    if (assetPath != null) 'asset': assetPath,
  };
}

/// A record to erase from iCloud for good (no tombstone).
typedef RecordRef = ({RecordType type, String id, ZoneRef zone});

/// The channel form of [ref]: `{type, id, zone}`.
Map<String, Object?> recordRefToWire(RecordRef ref) => {
  'type': ref.type.name,
  'id': ref.id,
  'zone': ref.zone.toString(),
};
