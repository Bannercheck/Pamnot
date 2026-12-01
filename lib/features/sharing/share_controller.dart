import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../data/store.dart';
import '../../state/app_controller.dart';
import '../sync/remote_batch.dart';
import '../sync/sync_controller.dart';
import '../sync/sync_outbound.dart' show saveIndex;
import '../sync/zone_ref.dart';
import 'share_bridge.dart';
import 'share_models.dart';

/// Which lists are shared and with whom, and the user's share actions.
///
/// A list is shared only by [share], from a user's tap: loading, syncing
/// and refreshing never start a share. A received list (`shared:<owner>:<id>`)
/// is shared while it is here; one of this user's own lists is shared once its share
/// has people in it.
///
/// Kept under [storeKey] as `{'v': 1, 'lists': {listId: [participant...]},
/// 'people': [member...]}`; every change is written at once, in order, and a
/// failed write never throws.
class ShareController extends ChangeNotifier implements ShareDirectory {
  ShareController({required this.app, required this.sync, required this.bridge, required this.store});

  final AppController app;
  final SyncController sync;
  final ShareBridge bridge;
  final KeyValueStore store;

  /// listId → participants, as last known.
  static const storeKey = 'shares';
  static const _version = 1;

  /// At most this many people are remembered for [knownPeople].
  static const _maxPeople = 200;

  /// The sync states in which iCloud takes new shares.
  static const _syncOn = {SyncState.syncing, SyncState.idle, SyncState.error, SyncState.storageFull};

  final Map<String, List<Participant>> _shares = {};
  final List<GroupMember> _people = [];
  Future<void> _saving = Future.value();

  /// Reads the stored shares and listens for share changes. An entry that
  /// cannot be read is skipped. A document that cannot be decoded leaves
  /// nothing known: everything else is done, then a [FormatException] tells
  /// the caller (sync then counts whether a list is shared as not known).
  /// Calls nothing native.
  Future<void> load() async {
    final doc = _decode(await store.read(storeKey));
    _shares.clear();
    _people.clear();
    final lists = doc?['lists'];
    if (lists is Map) {
      for (final MapEntry(:key, :value) in lists.entries) {
        if (key is! String || value is! List) continue;
        final people = [for (final p in value) ?Participant.fromWire(p)];
        if (people.isNotEmpty) _shares[key] = List.unmodifiable(people);
      }
    }
    final people = doc?['people'];
    if (people is List) _remember([for (final m in people) ?GroupMember.fromJson(m)]);
    bridge.onSignal = (_) => unawaited(refresh());
    notifyListeners();
    if (doc == null) throw const FormatException('Share document cannot be decoded');
  }

  /// The stored document; null when it cannot be decoded.
  static Map<Object?, Object?>? _decode(String? raw) {
    if (raw == null) return const {};
    try {
      final doc = jsonDecode(raw);
      if (doc is Map) return doc;
    } on FormatException {
      // Corrupt.
    }
    return null;
  }

  /// Asks the bridge who is in the share of [listId], or of every list that
  /// is shared or was (and, while sync is on, every list of this user, so
  /// another device of the owner learns its shares), and forgets lists that
  /// are gone. A list the bridge could not be asked about keeps what was
  /// last known.
  Future<void> refresh([String? listId]) async {
    final here = {for (final l in app.lists) l.id};
    final askOwn = _syncIsOn;
    final ids = listId != null
        ? [if (here.contains(listId)) listId]
        : [
            for (final id in here)
              if (ZoneRef.isSharedListId(id) || _shares.containsKey(id) || askOwn) id,
          ];
    var changed = false;
    if (listId == null) {
      final before = _shares.length;
      _shares.removeWhere((id, _) => !here.contains(id));
      changed = _shares.length != before;
    }
    for (final id in ids) {
      final people = await bridge.participants(ZoneRef.forList(id));
      if (people == null) continue;
      if (people.isEmpty) {
        changed = _shares.remove(id) != null || changed;
      } else {
        _shares[id] = List.unmodifiable(people);
        changed = true;
      }
    }
    if (changed) _changed();
  }

  @override
  String get me => sync.me;

  @override
  ShareInfo? infoFor(String listId) {
    if (!isShared(listId)) return null;
    return ShareInfo(
      listId: listId,
      isOwner: !ZoneRef.isSharedListId(listId),
      participants: _shares[listId] ?? const [],
    );
  }

  @override
  bool isShared(String listId) =>
      _shares.containsKey(listId) || (ZoneRef.isSharedListId(listId) && app.lists.any((l) => l.id == listId));

  @override
  String ownerOf(String listId) => ZoneRef.isSharedListId(listId) ? ZoneRef.forList(listId).owner! : me;

  bool get _syncIsOn => bridge.isSupported && app.settings.iCloudSync && _syncOn.contains(sync.status.state);

  /// Sync is on and the list is this user's own.
  bool canShare(String listId) =>
      _syncIsOn && !ZoneRef.isSharedListId(listId) && app.lists.any((l) => l.id == listId);

  /// Opens the system share sheet for [listId], inviting the members of
  /// [group]. The list is synced first, so its zone is in iCloud.
  Future<ShareOutcome> share(String listId, {ShareGroup? group}) async {
    if (!canShare(listId)) return ShareOutcome.failed;
    await sync.syncNow();
    final list = app.lists.where((l) => l.id == listId).firstOrNull;
    if (list == null) return ShareOutcome.failed;
    final invite = group?.members ?? const <GroupMember>[];
    final outcome = await bridge.present(ZoneRef.forList(listId), title: list.name, invite: invite);
    _remember(invite);
    await refresh(listId);
    _changed();
    return outcome;
  }

  /// The owner only; false when nothing was done.
  Future<bool> stopSharing(String listId) async {
    if (ZoneRef.isSharedListId(listId) || !_shares.containsKey(listId)) return false;
    if (!await _call('stop', () => bridge.stop(ZoneRef.forList(listId)))) return false;
    _shares.remove(listId);
    _changed();
    return true;
  }

  /// A participant only; false when nothing was done. The list and its
  /// tasks leave this device; nothing is deleted in iCloud.
  Future<bool> leave(String listId) async {
    if (!ZoneRef.isSharedListId(listId)) return false;
    final zone = ZoneRef.forList(listId);
    if (!await _call('leave', () => bridge.leave(zone))) return false;
    // Forgotten before the removal, so the next scan sends no tombstones
    // into a share this user no longer belongs to.
    final index = sync.index;
    index.forget([
      for (final k in index.keys)
        if (index[k]!.zone == zone) k,
    ]);
    app.applyRemote(RemoteBatch(
      removedLists: {listId},
      removedTasks: {
        for (final t in app.tasks)
          if (t.listId == listId) t.id,
      },
    ));
    unawaited(saveIndex(index));
    _shares.remove(listId);
    _changed();
    return true;
  }

  Future<bool> _call(String what, Future<void> Function() call) async {
    try {
      await call();
      return true;
    } on Exception catch (e) {
      debugPrint('Share $what failed: ${e.runtimeType}');
      return false;
    }
  }

  /// The people of earlier shares, once each, without this user.
  List<GroupMember> knownPeople() {
    final myNames = {
      for (final people in _shares.values)
        for (final p in people)
          if (p.isMe || (p.id.isNotEmpty && p.id == me)) _norm(p.name),
    };
    return UnmodifiableListView([
      for (final m in _people)
        if (!myNames.contains(_norm(m.name))) m,
    ]);
  }

  /// Adds the reachable [members] not yet known, keeping the newest
  /// [_maxPeople].
  void _remember(List<GroupMember> members) {
    final seen = {for (final m in _people) _contact(m)};
    for (final m in members) {
      if (m.isReachable && seen.add(_contact(m))) _people.add(m);
    }
    if (_people.length > _maxPeople) _people.removeRange(0, _people.length - _maxPeople);
  }

  static String _norm(String s) => s.trim().toLowerCase();

  /// The same person whatever the spacing or letter case of the address.
  static String _contact(GroupMember m) {
    final email = m.email?.trim().toLowerCase() ?? '';
    if (email.isNotEmpty) return 'e:$email';
    return 'p:${(m.phone ?? '').replaceAll(RegExp(r'[^0-9+]'), '')}';
  }

  /// `sync.onZonesRemoved`: shared zones that disappeared.
  void zonesRemoved(List<String> zones) {
    var changed = false;
    for (final z in zones) {
      final listId = ZoneRef.parse(z)?.localListId;
      if (listId != null && _shares.remove(listId) != null) changed = true;
    }
    if (changed) _changed();
  }

  void _changed() {
    notifyListeners();
    final doc = jsonEncode({
      'v': _version,
      'lists': {
        for (final MapEntry(:key, :value) in _shares.entries) key: [for (final p in value) p.toWire()],
      },
      'people': [for (final m in _people) m.toJson()],
    });
    _saving = _saving.then((_) => store.write(storeKey, doc)).catchError((Object e) {
      debugPrint('Shares not saved: ${e.runtimeType}');
    });
  }
}
