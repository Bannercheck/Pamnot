import '../../models/task.dart';
import '../../state/app_controller.dart';
import 'share_models.dart';
import 'task_policy.dart';

/// The [TaskPolicy] for shared lists: on a shared list a task alerts only on
/// its assignee's device, or its creator's when no one is assigned.
///
/// Skeleton: Task 28 fills it in. Until then it behaves like
/// [LocalTaskPolicy].
class SharedTaskPolicy implements TaskPolicy {
  /// Set by `main.dart`; while null this behaves like [LocalTaskPolicy].
  ShareDirectory? directory;

  @override
  String get me => '';

  @override
  bool alertsHere(TaskItem t) => true;
}

enum AssignmentNoteKind { assignedToMe, myAssignmentDone }

/// One "assigned to you" or "your assigned task was completed" notice.
class AssignmentNote {
  const AssignmentNote({required this.kind, required this.taskId, required this.title});

  final AssignmentNoteKind kind;
  final String taskId, title;
}

/// The notices that changes from other devices ([before] → [after]) give
/// [me].
List<AssignmentNote> assignmentNotes({
  required List<TaskItem> before,
  required List<TaskItem> after,
  required String me,
}) => const [];

/// Shows [notes] as local notifications; nothing when the setting is off.
Future<void> notifyAssignments(AppController app, List<AssignmentNote> notes) async {}

/// The open tasks assigned to [me].
List<TaskItem> assignedToMe(Iterable<TaskItem> tasks, String me) => const [];

/// [t] assigned to [assigneeId] by [me]; null clears the assignment.
TaskItem withAssignee(TaskItem t, String? assigneeId, String me) => t;
