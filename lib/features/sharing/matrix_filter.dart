import 'package:flutter/material.dart';

import '../../l10n/strings.dart';
import '../../models/task.dart';

/// The Matrix's "Assigned to me" filter: while on (and the selected list is
/// shared) the boxes show only the tasks assigned to this device's user.
/// The Matrix turns it off when another list is selected.
final assignedToMeOnly = ValueNotifier<bool>(false);

/// The tasks of [tasks] assigned to [me]; all of them when [me] is null.
/// Unlike `assignedToMe` it keeps finished ones, for a box's "Finished".
List<TaskItem> onlyAssignedTo(List<TaskItem> tasks, String? me) => me == null
    ? tasks
    : [
        for (final t in tasks)
          if (me.isNotEmpty && t.assigneeId == me) t,
      ];

/// The "Assigned to me" chip of the Matrix's top bar, bound to
/// [assignedToMeOnly]. An icon and a word, at least 44 pt tall.
class AssignedToMeChip extends StatelessWidget {
  const AssignedToMeChip({super.key});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return ValueListenableBuilder<bool>(
      valueListenable: assignedToMeOnly,
      builder: (context, on, _) => ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
        child: FilterChip(
          key: const Key('assigned-to-me'),
          avatar: const Icon(Icons.person_pin_outlined, size: 18),
          label: Text(s.assignedToMe),
          selected: on,
          showCheckmark: true,
          materialTapTargetSize: MaterialTapTargetSize.padded,
          onSelected: (v) => assignedToMeOnly.value = v,
        ),
      ),
    );
  }
}
