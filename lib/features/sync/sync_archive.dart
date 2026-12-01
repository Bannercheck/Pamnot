import '../../state/app_controller.dart';
import '../meetings/meetings_controller.dart';
import 'record_index.dart';
import 'remote_batch.dart';
import 'snapshot.dart';
import 'sync_archives.dart';
import 'zone_ref.dart';

/// The documents an account change archives, besides each note's ink.
const archivedDocuments = ['notes', 'tasks', 'reminders', 'habits', 'lists', MeetingsController.storeKey];

/// Copies this device's synced documents and every note's ink document to
/// `archive_<yyyyMMddHHmmss>_<key>` in the app's store, after writing what
/// is pending, and lists the archive in [SyncArchives] (Settings > iCloud >
/// Archived data). Throws when a copy cannot be written; nothing is removed.
Future<void> archiveLocalData(AppController app, MeetingsController meetings, DateTime at) async {
  await app.flush();
  await meetings.flush();
  String two(int v) => v.toString().padLeft(2, '0');
  final stamp = '${at.year.toString().padLeft(4, '0')}${two(at.month)}${two(at.day)}'
      '${two(at.hour)}${two(at.minute)}${two(at.second)}';
  final keys = [...archivedDocuments, for (final n in app.notes) 'ink_${n.id}'];
  final written = <String>[];
  for (final key in keys) {
    final doc = await app.store.read(key);
    if (doc == null) continue;
    await app.store.write('archive_${stamp}_$key', doc);
    written.add(key);
  }
  await SyncArchives(app.store).add(ArchiveEntry(
    stamp: stamp,
    at: at,
    keys: written,
    counts: {
      'lists': app.lists.where((l) => !ZoneRef.isSharedListId(l.id)).length,
      'tasks': app.tasks.where((t) => !ZoneRef.isSharedListId(t.listId)).length,
      'notes': app.notes.length,
      'reminders': app.reminders.length,
      'habits': app.habits.length,
      'meetings': meetings.meetings.length,
    },
  ));
}

/// Removes every list, task, note, reminder, habit and meeting from the
/// device in one step each; the app brings back its ready-made lists.
Future<void> clearLocalData(AppController app, MeetingsController meetings) async {
  app.applyRemote(RemoteBatch(
    removedLists: {for (final l in app.lists) l.id},
    removedTasks: {for (final t in app.tasks) t.id},
    removedNotes: {for (final n in app.notes) n.id},
    removedReminders: {for (final r in app.reminders) r.id},
    removedHabits: {for (final h in app.habits) h.id},
  ));
  meetings.applyRemote(const [], {for (final m in meetings.meetings) m.id});
  await app.flush();
  await meetings.flush();
}

/// After the old account's data was archived and removed: [index] holds
/// only what is left in [snapshot] (the ready-made lists), dated as a
/// migration dates them, all to be sent, and counts as migrated.
void restartIndex(RecordIndex index, Map<String, SnapshotItem> snapshot, DateTime now) {
  index.forget(index.keys.toList());
  for (final MapEntry(:key, value: item) in snapshot.entries) {
    if (item.placeholder) continue;
    index.adopt(key, item, updatedAt: item.pristine ? RecordIndex.pristineTime : (item.createdAt ?? now.toUtc()));
  }
  index.markAllDirty();
}
