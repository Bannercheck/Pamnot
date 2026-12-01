import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../sync/zone_ref.dart';
import 'share_models.dart';

/// How the system share sheet ended.
enum ShareOutcome { saved, stopped, cancelled, failed }

/// The native list sharing (ios/Runner/PamnotSharePlugin.swift). Every call
/// comes from a user's tap; the native side never starts sharing by itself.
abstract class ShareBridge {
  /// Whether this platform can share lists at all.
  bool get isSupported;

  /// Opens the system share sheet for [zone] (a private `list-<id>` zone),
  /// inviting [invite] with read-write access.
  Future<ShareOutcome> present(ZoneRef zone, {required String title, List<GroupMember> invite = const []});

  /// The people in the share of [zone]; empty when it is not shared, null
  /// when the native side could not be asked (the share may still be there).
  Future<List<Participant>?> participants(ZoneRef zone);

  /// Stops sharing [zone]; the owner only.
  Future<void> stop(ZoneRef zone);

  /// Leaves the shared [zone]; a participant only.
  Future<void> leave(ZoneRef zone);

  /// The system contact picker; null when nothing reachable was picked.
  Future<GroupMember?> pickContact();

  /// Called with 'shares' when a share changed (accepted, stopped, left).
  set onSignal(void Function(String signal)? handler);
}

/// No sharing on this platform. Calls nothing.
class NoShareBridge implements ShareBridge {
  @override
  bool get isSupported => false;

  @override
  Future<ShareOutcome> present(ZoneRef zone, {required String title, List<GroupMember> invite = const []}) async =>
      ShareOutcome.failed;

  @override
  Future<List<Participant>?> participants(ZoneRef zone) async => const [];

  @override
  Future<void> stop(ZoneRef zone) async {}

  @override
  Future<void> leave(ZoneRef zone) async {}

  @override
  Future<GroupMember?> pickContact() async => null;

  @override
  set onSignal(void Function(String signal)? handler) {}
}

/// The iOS bridge over 'app.pamnot/share'. The native side calls `signal`
/// with 'shares'. [present], [participants] and [pickContact] never throw:
/// a failed call is [ShareOutcome.failed] or null. [stop] and
/// [leave] pass native errors on as [PlatformException], so the caller
/// knows nothing changed.
class MethodChannelShareBridge implements ShareBridge {
  MethodChannelShareBridge() {
    _channel.setMethodCallHandler(_onCall);
  }

  static const _channel = MethodChannel('app.pamnot/share');

  static const _signals = {'shares'};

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
      debugPrint('share $method failed: ${e.code}');
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<ShareOutcome> present(ZoneRef zone, {required String title, List<GroupMember> invite = const []}) async {
    final raw = await _ask('present', {
      'zone': zone.toString(),
      'title': title,
      'invite': [
        for (final m in invite)
          if (m.isReachable) m.toInvite(),
      ],
    });
    return ShareOutcome.values.firstWhere((o) => o.name == raw, orElse: () => ShareOutcome.failed);
  }

  @override
  Future<List<Participant>?> participants(ZoneRef zone) async {
    final raw = await _ask('participants', {'zone': zone.toString()});
    if (raw is! List) return null;
    return List.unmodifiable([for (final p in raw) ?Participant.fromWire(p)]);
  }

  @override
  Future<void> stop(ZoneRef zone) => _channel.invokeMethod<void>('stop', {'zone': zone.toString()});

  @override
  Future<void> leave(ZoneRef zone) => _channel.invokeMethod<void>('leave', {'zone': zone.toString()});

  @override
  Future<GroupMember?> pickContact() async => GroupMember.fromJson(await _ask('pickContact'));
}

/// The channel bridge on iOS; [NoShareBridge] everywhere else.
ShareBridge createShareBridge() =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS ? MethodChannelShareBridge() : NoShareBridge();
