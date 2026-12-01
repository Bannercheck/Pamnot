import 'package:pamnot/features/sharing/share_bridge.dart';
import 'package:pamnot/features/sharing/share_models.dart';
import 'package:pamnot/features/sync/zone_ref.dart';

/// A share bridge the test drives: it records every call and answers with
/// the values set on it.
class FakeShareBridge implements ShareBridge {
  FakeShareBridge({this.isSupported = true});

  @override
  bool isSupported;

  /// What [present] answers.
  ShareOutcome outcome = ShareOutcome.saved;

  /// What [participants] answers.
  List<Participant> participantsValue = const [];

  /// While true, [participants] fails as an unreachable native side does.
  bool participantsFail = false;

  /// What [pickContact] answers.
  GroupMember? contact;

  /// Every [present], in order.
  final List<({ZoneRef zone, String title, List<GroupMember> invite})> presented = [];

  /// Every [stop] and [leave], in order.
  final List<ZoneRef> stopped = [], left = [];

  /// Every [participants] call, in order.
  final List<ZoneRef> asked = [];

  void Function(String signal)? _onSignal;

  /// The native side sends [signal] ('shares').
  void signal(String signal) => _onSignal?.call(signal);

  @override
  set onSignal(void Function(String signal)? handler) => _onSignal = handler;

  @override
  Future<ShareOutcome> present(ZoneRef zone, {required String title, List<GroupMember> invite = const []}) async {
    presented.add((zone: zone, title: title, invite: List.of(invite)));
    return outcome;
  }

  @override
  Future<List<Participant>?> participants(ZoneRef zone) async {
    asked.add(zone);
    return participantsFail ? null : participantsValue;
  }

  @override
  Future<void> stop(ZoneRef zone) async => stopped.add(zone);

  @override
  Future<void> leave(ZoneRef zone) async => left.add(zone);

  @override
  Future<GroupMember?> pickContact() async => contact;
}
