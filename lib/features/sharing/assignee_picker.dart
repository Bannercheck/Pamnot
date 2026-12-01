import 'package:flutter/material.dart';

import '../../l10n/strings.dart';
import '../../models/task.dart';
import '../features.dart';
import 'assignment.dart';
import 'assignee_avatar.dart';
import 'share_models.dart';

/// [t] after it moved to [listId]: a task can be assigned only to someone
/// who accepted [listId]'s share, so on a list that is not shared, or when
/// the assignee is not an accepted participant there, the assignee and who
/// assigned it are cleared. Otherwise [t] is returned as is.
TaskItem assignmentAfterMove(TaskItem t, String listId, ShareDirectory dir) {
  if (t.assigneeId == null && t.assignedBy == null) return t;
  final info = dir.infoFor(listId);
  if (info == null) return withAssignee(t, null, dir.me);
  final id = t.assigneeId;
  if (id == null || id.isEmpty || info.assignable.any((p) => p.id == id)) return t;
  return withAssignee(t, null, dir.me);
}

/// The task editor's "Assignee" row: "No one" and every participant of the
/// shared list [listId] who accepted; invitees still pending are shown
/// dimmed and labelled, and cannot be chosen. Nothing on a list that is not
/// shared.
///
/// Keys: `assignee-none`, `assignee-<participantId>`, `assignee-pending-<n>`.
class AssigneePicker extends StatelessWidget {
  const AssigneePicker({super.key, required this.listId, required this.value, required this.onChanged});

  final String listId;

  /// The assignee's id; null for no one.
  final String? value;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    final shares = Features.of(context).shares;
    return ListenableBuilder(
      listenable: shares,
      builder: (context, _) {
        final info = shares.infoFor(listId);
        if (info == null) return const SizedBox.shrink();
        final s = S.of(context);
        final t = Theme.of(context);
        final people = info.assignable.where((p) => p.id.isNotEmpty).toList();
        final pending = info.participants.where((p) => p.status == ParticipantStatus.pending).toList();
        final chosen = people.any((p) => p.id == value) ? value : null;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 16),
            Text(s.assignee, style: t.textTheme.labelLarge?.copyWith(color: t.colorScheme.onSurfaceVariant)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _chip(
                  key: const Key('assignee-none'),
                  avatar: const Icon(Icons.person_off_outlined, size: 18),
                  label: s.assigneeNone,
                  selected: value == null || value!.isEmpty,
                  onSelected: () => onChanged(null),
                ),
                for (final p in people)
                  _chip(
                    key: Key('assignee-${p.id}'),
                    avatar: AssigneeAvatar(participant: p, size: 22),
                    label: p.name,
                    selected: chosen == p.id,
                    onSelected: () => onChanged(p.id),
                  ),
                for (final (i, p) in pending.indexed)
                  _chip(
                    key: Key('assignee-pending-$i'),
                    avatar: Opacity(opacity: 0.6, child: AssigneeAvatar(participant: p, size: 22)),
                    label: '${p.name} · ${s.sharePending}',
                    selected: false,
                  ),
              ],
            ),
          ],
        );
      },
    );
  }

  /// A choice chip at least 44 pt tall whose label wraps rather than
  /// overflows at large text; without [onSelected] it is disabled (dimmed).
  static Widget _chip({
    required Key key,
    required Widget avatar,
    required String label,
    required bool selected,
    VoidCallback? onSelected,
  }) => ChoiceChip(
    key: key,
    avatar: avatar,
    label: Text(label, softWrap: true),
    selected: selected,
    showCheckmark: true,
    materialTapTargetSize: MaterialTapTargetSize.padded,
    onSelected: onSelected == null ? null : (_) => onSelected(),
  );
}
