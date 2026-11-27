import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../../data/store.dart';
import 'meeting.dart';

/// The meeting notes kept on this device.
///
/// Skeleton: the store, its rules and the tests come with the meetings
/// store task. Until then every call is harmless and nothing is written.
class MeetingsController extends ChangeNotifier {
  MeetingsController({required this.store, required this._now, String Function()? newId})
      : _newId = newId ?? const Uuid().v4;

  /// Where the document under [storeKey] is kept.
  final KeyValueStore store;

  static const storeKey = 'meetings';

  final DateTime Function() _now;
  final String Function() _newId;

  final List<Meeting> _meetings = [];

  /// Newest first.
  UnmodifiableListView<Meeting> get meetings => UnmodifiableListView(_meetings);

  Future<void> load() async {}

  Meeting? byId(String id) => null;

  List<Meeting> search(String query) => const [];

  Meeting begin({required String title, required String locale}) {
    final now = _now();
    return Meeting(id: _newId(), title: title, startedAt: now, locale: locale, updatedAt: now, open: true);
  }

  Future<void> appendSegment(String id, MeetingSegment s) async {}

  Future<void> finish(String id, Duration duration) async {}

  void rename(String id, String title) {}

  void markAdded(String id, String taskId) {}

  Meeting? delete(String id) => null;

  void restore(Meeting m) {}

  void applyRemote(List<Meeting> upserts, Set<String> removed) {}

  Future<void> flush() async {}
}
