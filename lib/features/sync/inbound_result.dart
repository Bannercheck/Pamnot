import '../../models/task.dart';
import 'zone_ref.dart';

/// What applying one batch left for the caller.
class InboundResult {
  const InboundResult({
    this.repush = const {},
    this.removedShared = const [],
    this.removedPrivate = const [],
    this.retombstone = const {},
    this.tasksBefore,
    this.newSharedZones = const {},
  });

  /// Shared zones this batch brought the first records of (a share
  /// accepted), by [ZoneRef.toString].
  final Set<String> newSharedZones;

  /// Records whose merged or local version iCloud has to get.
  final Set<String> repush;

  /// Shared zones that disappeared, by [ZoneRef.toString].
  final List<String> removedShared;

  /// This account's own zones that disappeared (deleted from another
  /// device), by [ZoneRef.toString]. Nothing was removed here.
  final List<String> removedPrivate;

  /// Records that came back into a zone this device moved them out of,
  /// with that zone: a tombstone has to go there again.
  final Map<String, ZoneRef> retombstone;

  /// The tasks before the batch, when it changed tasks or lists.
  final List<TaskItem>? tasksBefore;
}
