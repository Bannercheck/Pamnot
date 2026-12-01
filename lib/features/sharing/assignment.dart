import '../../models/task.dart';
import '../../state/app_controller.dart';
import 'share_models.dart';
import 'task_policy.dart';

/// The [TaskPolicy] for shared lists: on a shared list a task alerts only on
/// its assignee's device, or its creator's when no one is assigned. A task
/// whose creator is unknown counts as the list owner's. On a list that is
/// not shared every task alerts, so all of one person's devices ring.
class SharedTaskPolicy implements TaskPolicy {
  /// Set by `main.dart`; while null this behaves like [LocalTaskPolicy].
  ShareDirectory? directory;

  @override
  String get me => directory?.me ?? '';

  @override
  bool alertsHere(TaskItem t) {
    final dir = directory;
    if (dir == null || !dir.isShared(t.listId)) return true;
    final me = dir.me;
    // Without knowing who this device is, no shared task rings here.
    if (me.isEmpty) return false;
    final assignee = t.assigneeId;
    if (assignee != null && assignee.isNotEmpty) return assignee == me;
    final creator = t.createdBy;
    return (creator != null && creator.isNotEmpty ? creator : dir.ownerOf(t.listId)) == me;
  }
}

enum AssignmentNoteKind { assignedToMe, myAssignmentDone }

/// One "assigned to you" or "your assigned task was completed" notice.
class AssignmentNote {
  const AssignmentNote({required this.kind, required this.taskId, required this.title});

  final AssignmentNoteKind kind;
  final String taskId, title;
}

/// The notices that changes from other devices ([before] → [after]) give
/// [me]: an open task newly assigned to [me] by someone else, and a task
/// [me] assigned that someone else just finished. Each kind comes at most
/// once per task; nothing while [me] is unknown.
List<AssignmentNote> assignmentNotes({
  required List<TaskItem> before,
  required List<TaskItem> after,
  required String me,
}) {
  if (me.isEmpty) return const [];
  final old = {for (final t in before) t.id: t};
  final seen = <(AssignmentNoteKind, String)>{};
  final notes = <AssignmentNote>[];
  void add(AssignmentNoteKind kind, TaskItem t) {
    if (seen.add((kind, t.id))) notes.add(AssignmentNote(kind: kind, taskId: t.id, title: t.title));
  }

  for (final t in after) {
    final prev = old[t.id];
    if (!t.done && t.assigneeId == me && prev?.assigneeId != me && t.assignedBy != me) {
      add(AssignmentNoteKind.assignedToMe, t);
    }
    if (t.done && prev != null && !prev.done && t.assignedBy == me && t.completedBy != me) {
      add(AssignmentNoteKind.myAssignmentDone, t);
    }
  }
  return notes;
}

/// Shows [notes] as local notifications; nothing when the setting is off or
/// notifications are not allowed (permission is never asked for here).
Future<void> notifyAssignments(AppController app, List<AssignmentNote> notes) async {
  if (notes.isEmpty || !app.settings.assignNotifications) return;
  if (!await app.scheduler.isGranted()) return;
  final s = app.strings;
  for (final n in notes) {
    final text = switch (n.kind) {
      AssignmentNoteKind.assignedToMe => s.assignedNotice(n.title),
      AssignmentNoteKind.myAssignmentDone => s.assignedDoneNotice(n.title),
    };
    await app.scheduler.showNow(text, '');
  }
}

/// The open tasks assigned to [me].
List<TaskItem> assignedToMe(Iterable<TaskItem> tasks, String me) => [
  if (me.isNotEmpty)
    for (final t in tasks)
      if (!t.done && t.assigneeId == me) t,
];

/// [t] assigned to [assigneeId] by [me]; null (or '') clears both the
/// assignee and who assigned it.
TaskItem withAssignee(TaskItem t, String? assigneeId, String me) {
  final id = assigneeId == null || assigneeId.isEmpty ? null : assigneeId;
  return t.copyWith(assigneeId: () => id, assignedBy: () => id == null || me.isEmpty ? null : me);
}
