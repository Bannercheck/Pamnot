import 'package:flutter/foundation.dart';

import '../../data/store.dart';
import '../../state/app_controller.dart';
import '../sync/sync_controller.dart';
import 'share_bridge.dart';
import 'share_models.dart';

/// Which lists are shared and with whom, and the user's share actions.
///
/// Skeleton: Task 27 fills it in. Until then nothing is shared and every
/// action is refused without calling the [bridge].
class ShareController extends ChangeNotifier implements ShareDirectory {
  ShareController({required this.app, required this.sync, required this.bridge, required this.store});

  final AppController app;
  final SyncController sync;
  final ShareBridge bridge;
  final KeyValueStore store;

  /// listId → participants, as last known.
  static const storeKey = 'shares';

  Future<void> load() async {}

  Future<void> refresh([String? listId]) async {}

  @override
  String get me => sync.me;

  @override
  ShareInfo? infoFor(String listId) => null;

  @override
  bool isShared(String listId) => false;

  @override
  String ownerOf(String listId) => me;

  /// Sync is on and the list is this user's own.
  bool canShare(String listId) => false;

  Future<ShareOutcome> share(String listId, {ShareGroup? group}) async => ShareOutcome.failed;

  /// The owner only; false when nothing was done.
  Future<bool> stopSharing(String listId) async => false;

  /// A participant only; false when nothing was done.
  Future<bool> leave(String listId) async => false;

  /// The people of earlier shares, once each, without this user.
  List<GroupMember> knownPeople() => const [];

  /// `sync.onZonesRemoved`: shared zones that disappeared.
  void zonesRemoved(List<String> zones) {}
}
