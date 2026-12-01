import 'package:pamnot/features/sync/sync_bridge.dart';
import 'package:pamnot/features/sync/sync_record.dart';
import 'package:pamnot/features/sync/zone_ref.dart';

/// A sync bridge the test drives: it records what was sent and hands out
/// the batches queued in [inbox]. Like the native side, [take] gives the
/// same batch again until it is acknowledged.
class FakeSyncBridge implements SyncBridge {
  FakeSyncBridge({
    this.isSupported = true,
    this.statusValue = const BridgeStatus(account: CloudAccount.available, me: '_me', initialFetchDone: true),
  });

  @override
  bool isSupported;

  /// What [start] and [status] answer.
  BridgeStatus statusValue;

  /// Every record pushed, in order.
  final List<SyncRecord> pushed = [];

  /// Every record erased, in order.
  final List<RecordRef> erased = [];

  /// Every zone erased, in order.
  final List<ZoneRef> erasedZones = [];

  /// Every acknowledged token, in order.
  final List<String> acked = [];

  /// Batches waiting; [take] returns the first, [ack] removes it.
  final List<IncomingBatch> inbox = [];

  /// The `enabled` of every [start] and [setEnabled], in order.
  final List<bool> starts = [], enabledCalls = [];

  /// How many times each call was made.
  int syncNows = 0, resets = 0, deletes = 0, takes = 0;

  void Function(String signal)? _onSignal;

  /// The native side sends [signal] ('inbox' or 'status').
  void signal(String signal) => _onSignal?.call(signal);

  @override
  set onSignal(void Function(String signal)? handler) => _onSignal = handler;

  @override
  Future<BridgeStatus> start({required bool enabled}) async {
    starts.add(enabled);
    return statusValue;
  }

  @override
  Future<BridgeStatus> status() async => statusValue;

  @override
  Future<void> push(List<SyncRecord> records) async => pushed.addAll(records);

  @override
  Future<void> erase(List<RecordRef> refs) async => erased.addAll(refs);

  @override
  Future<void> eraseZones(List<ZoneRef> zones) async => erasedZones.addAll(zones);

  @override
  Future<IncomingBatch> take({int max = 200}) async {
    takes++;
    return inbox.isEmpty ? IncomingBatch.empty : inbox.first;
  }

  @override
  Future<void> ack(String token) async {
    acked.add(token);
    inbox.removeWhere((b) => b.token == token);
  }

  @override
  Future<void> syncNow() async => syncNows++;

  @override
  Future<void> setEnabled(bool enabled) async => enabledCalls.add(enabled);

  @override
  Future<void> deleteCloudData() async => deletes++;

  @override
  Future<void> reset() async {
    resets++;
    inbox.clear();
  }

  /// The records iCloud holds for [refetch], by `<type>:<id>`, channel form.
  final Map<String, Map<String, Object?>> cloud = {};

  /// Every ref asked for again, in order.
  final List<RecordRef> refetched = [];

  /// The next [refetch] throws once.
  bool failNextRefetch = false;

  int _refetches = 0;

  @override
  Future<void> refetch(List<RecordRef> refs) async {
    if (failNextRefetch) {
      failNextRefetch = false;
      throw StateError('refetch failed');
    }
    refetched.addAll(refs);
    final found = [for (final r in refs) ?cloud['${r.type.name}:${r.id}']];
    if (found.isNotEmpty) inbox.add(IncomingBatch(token: 'refetch-${++_refetches}', records: found));
  }
}
