import 'package:pamnot/features/sync/sync_record.dart';
import 'package:pamnot/features/sync/zone_ref.dart';
import 'package:pamnot/models/task.dart';
import 'package:pamnot/models/task_list.dart';

import 'sync_harness.dart';

/// Records another device or another person would send, for the sync tests.

Set<String> recordKeys(Iterable<SyncRecord> rs) => {for (final r in rs) r.key};

SyncRecord sharedList(String owner, String id) => SyncRecord(
  type: RecordType.list,
  id: id,
  zone: ZoneRef.shared(owner, 'list-$id'),
  updatedAt: created,
  payload: TaskList(id: id, name: 'Ortak').toJson(),
);

SyncRecord sharedTask(String owner, String listId, String id, {DateTime? at, String title = 'Ortak görev'}) =>
    SyncRecord(
      type: RecordType.task,
      id: id,
      zone: ZoneRef.shared(owner, 'list-$listId'),
      updatedAt: at ?? created,
      payload: TaskItem(id: id, title: title, createdAt: created, listId: 'shared:$owner:$listId').toJson(),
    );

SyncRecord sharedTombstone(String owner, String listId, String id, DateTime at) => SyncRecord(
  type: RecordType.task,
  id: id,
  zone: ZoneRef.shared(owner, 'list-$listId'),
  updatedAt: at,
  deleted: true,
);

SyncRecord privateList(String id) => SyncRecord(
  type: RecordType.list,
  id: id,
  zone: ZoneRef.private('list-$id'),
  updatedAt: created,
  payload: TaskList(id: id, name: 'Özel', order: 9).toJson(),
);

SyncRecord taskIn(String listId, String id, {DateTime? at, String title = 'Uzak görev', bool deleted = false}) =>
    SyncRecord(
      type: RecordType.task,
      id: id,
      zone: ZoneRef.forList(listId),
      updatedAt: at ?? created,
      deleted: deleted,
      payload: deleted ? const {} : TaskItem(id: id, title: title, createdAt: created, listId: listId).toJson(),
    );
