import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../../data/store.dart';
import 'share_models.dart';

/// The share groups ("Family", "Work"), kept on this device only and never
/// synced. Stored as one document under [storeKey]: `{'v': 1, 'items': [...]}`.
///
/// Every change is written at once, in order; a failed write never throws.
class GroupsStore extends ChangeNotifier {
  GroupsStore(this.store);

  final KeyValueStore store;

  static const storeKey = 'share_groups';
  static const _version = 1;

  final List<ShareGroup> _groups = [];
  Future<void> _saving = Future.value();

  UnmodifiableListView<ShareGroup> get groups => UnmodifiableListView(_groups);

  /// Reads the stored groups. A corrupt document means no groups; a group
  /// that cannot be read, or repeats an id, is skipped.
  Future<void> load() async {
    final loaded = <ShareGroup>[];
    final seen = <String>{};
    for (final item in _decodeItems(await store.read(storeKey))) {
      final g = ShareGroup.fromJson(item);
      if (g != null && seen.add(g.id)) loaded.add(g);
    }
    _groups
      ..clear()
      ..addAll(loaded);
    notifyListeners();
  }

  static List<Object?> _decodeItems(String? raw) {
    if (raw == null) return const [];
    try {
      final doc = jsonDecode(raw);
      if (doc is Map && doc['items'] is List) return doc['items'] as List;
    } on FormatException {
      // Corrupt: no groups.
    }
    return const [];
  }

  /// A new group called [name] (trimmed), last in the list.
  ShareGroup add(String name) {
    final g = ShareGroup(id: const Uuid().v4(), name: name.trim());
    _groups.add(g);
    _changed();
    return g;
  }

  /// A blank [name] keeps the old one.
  void rename(String id, String name) {
    final n = name.trim();
    if (n.isEmpty) return;
    _update(id, (g) => g.copyWith(name: n));
  }

  void remove(String id) {
    final before = _groups.length;
    _groups.removeWhere((g) => g.id == id);
    if (_groups.length != before) _changed();
  }

  /// A member with neither e-mail nor phone is not added: no invitation
  /// could reach them.
  void addMember(String groupId, GroupMember m) {
    if (!m.isReachable) return;
    _update(groupId, (g) => g.copyWith(members: List.unmodifiable([...g.members, m])));
  }

  void removeMember(String groupId, int index) => _update(groupId, (g) {
    if (index < 0 || index >= g.members.length) return null;
    return g.copyWith(members: List.unmodifiable([...g.members]..removeAt(index)));
  });

  /// Replaces the group [id] with what [change] returns; null changes nothing.
  void _update(String id, ShareGroup? Function(ShareGroup g) change) {
    final i = _groups.indexWhere((g) => g.id == id);
    if (i < 0) return;
    final next = change(_groups[i]);
    if (next == null) return;
    _groups[i] = next;
    _changed();
  }

  void _changed() {
    notifyListeners();
    final doc = jsonEncode({
      'v': _version,
      'items': [for (final g in _groups) g.toJson()],
    });
    _saving = _saving.then((_) => store.write(storeKey, doc)).catchError((Object e) {
      debugPrint('Share groups not saved: ${e.runtimeType}');
    });
  }
}
