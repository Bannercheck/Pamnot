import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'sync_record.dart';
import 'zone_ref.dart';

/// The device's iCloud account as CloudKit reports it.
enum CloudAccount { available, noAccount, restricted, unknown }

/// What the native sync engine reports about itself.
class BridgeStatus {
  const BridgeStatus({
    this.account = CloudAccount.unknown,
    this.me = '',
    this.pending = 0,
    this.lastSync,
    this.error,
    this.initialFetchDone = false,
    this.fetching = false,
  });

  final CloudAccount account;

  /// The signed-in user's record name; '' when unknown.
  final String me;

  /// Changes waiting to be sent.
  final int pending;

  /// The last successful exchange with iCloud (UTC).
  final DateTime? lastSync;

  /// The last error, one of [errors]; null when there is none.
  final String? error;

  /// Since the engine started, it finished fetching at least once: every
  /// change iCloud had then is in the inbox.
  final bool initialFetchDone;

  /// The engine is fetching right now: more batches may still come.
  final bool fetching;

  static const errors = {'quota', 'network', 'failed'};

  /// Reads the channel answer `{account, me, pending, lastSync?, error?,
  /// initialFetchDone?, fetching?}`.
  /// A missing or wrong field takes its default; an unknown error is
  /// 'failed'; anything that is not a map is an unknown account that failed.
  factory BridgeStatus.fromWire(Object? raw) {
    if (raw is! Map) return failed;
    final account = raw['account'];
    final me = raw['me'];
    final pending = raw['pending'];
    final last = raw['lastSync'];
    final error = raw['error'];
    return BridgeStatus(
      account: CloudAccount.values.firstWhere((a) => a.name == account, orElse: () => CloudAccount.unknown),
      me: me is String ? me : '',
      pending: pending is int && pending > 0 ? pending : 0,
      lastSync: last is int && last > 0 ? DateTime.fromMillisecondsSinceEpoch(last, isUtc: true) : null,
      error: error == null ? null : (errors.contains(error) ? error as String : 'failed'),
      initialFetchDone: raw['initialFetchDone'] == true,
      fetching: raw['fetching'] == true,
    );
  }

  /// The bridge could not be asked.
  static const failed = BridgeStatus(error: 'failed');
}

/// One batch of changes from iCloud, as the native side stored it. Records
/// are raw and untrusted; the caller validates them. Acknowledge with
/// [SyncBridge.ack] after applying, or the same batch comes again.
class IncomingBatch {
  const IncomingBatch({
    required this.token,
    this.records = const [],
    this.conflicts = const [],
    this.removedZones = const [],
    this.sent = const [],
    this.failed = const [],
    this.account,
  });

  /// Nothing waiting.
  static const empty = IncomingBatch(token: '');

  /// What [SyncBridge.ack] takes; '' for [empty].
  final String token;

  /// Records changed or deleted on another device, in the channel form.
  final List<Map<String, Object?>> records;

  /// The server's versions of records this device sent but lost the race.
  final List<Map<String, Object?>> conflicts;

  /// Zones deleted in iCloud, by [ZoneRef.toString].
  final List<String> removedZones;

  /// Keys of records iCloud saved.
  final List<String> sent;

  /// Keys of records iCloud refused, with a code (`quota`, …).
  final List<({String key, String code})> failed;

  /// `signedIn`, `signedOut` or `switched`; null when unchanged.
  final String? account;

  static const accounts = {'signedIn', 'signedOut', 'switched'};

  bool get isEmpty =>
      records.isEmpty && conflicts.isEmpty && removedZones.isEmpty && sent.isEmpty && failed.isEmpty && account == null;

  /// Reads the channel answer `{token, records, conflicts, removedZones,
  /// sent, failed, account?}`. Without a non-empty string token it is
  /// [empty]; a field of the wrong shape is empty and a wrong item is
  /// skipped. Never throws.
  factory IncomingBatch.fromWire(Object? raw) {
    if (raw is! Map) return empty;
    final token = raw['token'];
    if (token is! String || token.isEmpty) return empty;
    final account = raw['account'];
    return IncomingBatch(
      token: token,
      records: _maps(raw['records']),
      conflicts: _maps(raw['conflicts']),
      removedZones: _strings(raw['removedZones']),
      sent: _strings(raw['sent']),
      failed: [
        for (final f in _maps(raw['failed']))
          if (f case {'key': final String key, 'code': final String code}) (key: key, code: code),
      ],
      account: accounts.contains(account) ? account as String : null,
    );
  }

  static List<Map<String, Object?>> _maps(Object? v) => v is List
      ? List.unmodifiable([
          for (final item in v)
            if (item is Map)
              {
                for (final e in item.entries)
                  if (e.key is String) e.key as String: e.value,
              },
        ])
      : const [];

  static List<String> _strings(Object? v) => v is List ? List.unmodifiable(v.whereType<String>()) : const [];
}

/// The native iCloud sync engine (ios/Runner/PamnotSyncPlugin.swift).
abstract class SyncBridge {
  /// Whether this platform can sync at all.
  bool get isSupported;

  /// Starts the engine when [enabled]; reads the account either way.
  Future<BridgeStatus> start({required bool enabled});

  /// Queues [records] to save; deleted ones go as records marked deleted.
  Future<void> push(List<SyncRecord> records);

  /// Erases records for good: tombstones after 30 days, and the old copy of
  /// a record that moved zone.
  Future<void> erase(List<RecordRef> refs);
  Future<void> eraseZones(List<ZoneRef> zones);

  /// The oldest waiting batch of at most [max] records, or [IncomingBatch.empty].
  Future<IncomingBatch> take({int max = 200});

  /// The batch [token] was applied; it is dropped.
  Future<void> ack(String token);
  Future<void> syncNow();
  Future<BridgeStatus> status();
  Future<void> setEnabled(bool enabled);
  Future<void> deleteCloudData();

  /// After an account change: the engine state and the inbox are cleared.
  Future<void> reset();

  /// Reads [refs] from iCloud again, whatever the engine has seen: those
  /// found come into the inbox as an ordinary batch, those not found are
  /// skipped. Completes once that batch is in the inbox.
  Future<void> refetch(List<RecordRef> refs);

  /// Called with 'inbox' (a batch is waiting) or 'status' (status changed).
  set onSignal(void Function(String signal)? handler);
}

/// No iCloud on this platform. Calls nothing.
class NoSyncBridge implements SyncBridge {
  @override
  bool get isSupported => false;

  @override
  Future<BridgeStatus> start({required bool enabled}) async => const BridgeStatus();

  @override
  Future<void> push(List<SyncRecord> records) async {}

  @override
  Future<void> erase(List<RecordRef> refs) async {}

  @override
  Future<void> eraseZones(List<ZoneRef> zones) async {}

  @override
  Future<IncomingBatch> take({int max = 200}) async => IncomingBatch.empty;

  @override
  Future<void> ack(String token) async {}

  @override
  Future<void> syncNow() async {}

  @override
  Future<BridgeStatus> status() async => const BridgeStatus();

  @override
  Future<void> setEnabled(bool enabled) async {}

  @override
  Future<void> deleteCloudData() async {}

  @override
  Future<void> reset() async {}

  @override
  Future<void> refetch(List<RecordRef> refs) async {}

  @override
  set onSignal(void Function(String signal)? handler) {}
}

/// The iOS bridge over 'app.pamnot/sync'. The native side calls `signal`
/// with 'inbox' or 'status'. [start], [status] and [take] never throw: a
/// failed call is [BridgeStatus.failed] or [IncomingBatch.empty]. The other
/// methods pass native errors on as [PlatformException], so the caller keeps
/// its changes for the next round.
class MethodChannelSyncBridge implements SyncBridge {
  MethodChannelSyncBridge() {
    _channel.setMethodCallHandler(_onCall);
  }

  static const _channel = MethodChannel('app.pamnot/sync');

  /// The most records the native side takes in one call.
  static const maxBatch = 500;

  static const _signals = {'inbox', 'status'};

  void Function(String signal)? _onSignal;

  Future<Object?> _onCall(MethodCall call) async {
    if (call.method != 'signal') throw MissingPluginException();
    final signal = call.arguments;
    if (signal is String && _signals.contains(signal)) _onSignal?.call(signal);
    return null;
  }

  @override
  set onSignal(void Function(String signal)? handler) => _onSignal = handler;

  @override
  bool get isSupported => true;

  Future<Object?> _ask(String method, [Object? args]) async {
    try {
      return await _channel.invokeMethod<Object?>(method, args);
    } on PlatformException catch (e) {
      debugPrint('sync $method failed: ${e.code}');
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<BridgeStatus> start({required bool enabled}) async =>
      BridgeStatus.fromWire(await _ask('start', {'enabled': enabled}));

  @override
  Future<BridgeStatus> status() async => BridgeStatus.fromWire(await _ask('status'));

  @override
  Future<IncomingBatch> take({int max = 200}) async =>
      IncomingBatch.fromWire(await _ask('take', {'max': max.clamp(1, maxBatch)}));

  @override
  Future<void> push(List<SyncRecord> records) => _channel.invokeMethod<void>('push', {
    'records': [for (final r in records) r.toWire()],
  });

  @override
  Future<void> erase(List<RecordRef> refs) => _channel.invokeMethod<void>('erase', {
    'refs': [for (final r in refs) recordRefToWire(r)],
  });

  @override
  Future<void> eraseZones(List<ZoneRef> zones) => _channel.invokeMethod<void>('eraseZones', {
    'zones': [for (final z in zones) z.toString()],
  });

  @override
  Future<void> ack(String token) => _channel.invokeMethod<void>('ack', {'token': token});

  @override
  Future<void> syncNow() => _channel.invokeMethod<void>('syncNow');

  @override
  Future<void> setEnabled(bool enabled) => _channel.invokeMethod<void>('setEnabled', {'enabled': enabled});

  @override
  Future<void> deleteCloudData() => _channel.invokeMethod<void>('deleteCloudData');

  @override
  Future<void> reset() => _channel.invokeMethod<void>('reset');

  /// At most [maxBatch] refs go in one call.
  @override
  Future<void> refetch(List<RecordRef> refs) async {
    for (var i = 0; i < refs.length; i += maxBatch) {
      final chunk = refs.sublist(i, i + maxBatch > refs.length ? refs.length : i + maxBatch);
      await _channel.invokeMethod<void>('refetch', {
        'refs': [for (final r in chunk) recordRefToWire(r)],
      });
    }
  }
}

/// The channel bridge on iOS; [NoSyncBridge] everywhere else.
SyncBridge createSyncBridge() =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS ? MethodChannelSyncBridge() : NoSyncBridge();
