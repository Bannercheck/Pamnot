import 'package:flutter/material.dart';

import '../../l10n/strings.dart';
import '../../theme/pamnot_theme.dart';
import '../features.dart';
import 'share_bridge.dart';
import 'share_models.dart';

/// Share for the list [listId], from a user's tap.
///
/// With sync off it only explains that iCloud sync is needed and calls
/// nothing native. A list that is already shared goes straight to the system
/// screen, where the owner manages the people. Otherwise a sheet offers the
/// share groups and "Share without a group"; the choice opens the system
/// share screen through [ShareController.share].
Future<void> showShareSheet(BuildContext context, String listId) async {
  final s = S.of(context);
  final shares = Features.of(context).shares;
  final groups = Features.of(context).groups;
  if (!shares.canShare(listId)) {
    await showShareMessage(context, s.shareNeedsICloud);
    return;
  }
  ShareGroup? group;
  if (!shares.isShared(listId)) {
    final choice = await showModalBottomSheet<_GroupChoice>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 640),
      builder: (_) => _GroupPicker(groups: groups.groups),
    );
    if (choice == null) return;
    group = choice.group;
  }
  final outcome = await shares.share(listId, group: group);
  if (outcome == ShareOutcome.failed && context.mounted) {
    await showShareMessage(context, s.shareFailed);
  }
}

/// Shows [message] in a dialog with a single "Done" button.
///
/// A dialog, not a SnackBar: Share, Stop sharing and Leave are also reached
/// from the list editor's modal sheet, which would cover a SnackBar drawn on
/// the Scaffold below it.
Future<void> showShareMessage(BuildContext context, String message) {
  final s = S.of(context);
  return showDialog<void>(
    context: context,
    builder: (dialog) => AlertDialog(
      content: Text(message),
      actions: [
        TextButton(
          autofocus: true,
          style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
          onPressed: () => Navigator.pop(dialog),
          child: Text(s.done),
        ),
      ],
    ),
  );
}

/// What the group picker returned; [group] is null for "without a group".
class _GroupChoice {
  const _GroupChoice(this.group);

  final ShareGroup? group;
}

class _GroupPicker extends StatelessWidget {
  const _GroupPicker({required this.groups});

  final List<ShareGroup> groups;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final t = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Semantics(header: true, child: Text(s.sharePickGroup, style: t.textTheme.titleLarge)),
          ),
          for (final g in groups)
            ListTile(
              key: Key('share-group-${g.id}'),
              leading: const Icon(Icons.group_outlined),
              title: Text(g.name),
              subtitle: Text(s.groupMembers(g.members.length)),
              onTap: () => Navigator.pop(context, _GroupChoice(g)),
            ),
          ListTile(
            key: const Key('share-no-group'),
            leading: const Icon(Icons.person_add_alt_outlined),
            title: Text(s.shareNoGroup),
            onTap: () => Navigator.pop(context, const _GroupChoice(null)),
          ),
        ],
      ),
    );
  }
}

/// The People section of a shared list: the owner, those who accepted, and
/// the pending invitees, faded and labelled "Invitation pending" so colour
/// is never the only cue.
class SharePeople extends StatelessWidget {
  const SharePeople({super.key, required this.info});

  final ShareInfo info;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final t = Theme.of(context);
    final c = t.colorScheme;
    int rank(Participant p) => p.isOwner ? 0 : (p.status == ParticipantStatus.accepted ? 1 : 2);
    final people = [
      for (final p in info.participants)
        if (p.status != ParticipantStatus.removed) p,
    ]..sort((a, b) => rank(a).compareTo(rank(b)));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          header: true,
          child: Text(s.sharePeople, style: t.textTheme.labelLarge?.copyWith(color: c.onSurfaceVariant)),
        ),
        for (final p in people) _PersonRow(person: p),
      ],
    );
  }
}

class _PersonRow extends StatelessWidget {
  const _PersonRow({required this.person});

  final Participant person;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final t = Theme.of(context);
    final c = t.colorScheme;
    final pending = person.status == ParticipantStatus.pending;
    final note = person.isOwner ? s.shareOwner : (pending ? s.sharePending : null);
    // Faded, yet onSurfaceVariant keeps ≥ 4.5:1 on the sheet in both themes.
    final nameColor = pending ? c.onSurfaceVariant : c.onSurface;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            ExcludeSemantics(
              child: Opacity(
                opacity: pending ? 0.6 : 1,
                child: CircleAvatar(
                  radius: 16,
                  backgroundColor: pastelAt(person.colorIndex).accent,
                  child: Text(person.initials, style: t.textTheme.labelMedium?.copyWith(color: inkOnPastel)),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    person.name,
                    style: t.textTheme.bodyLarge?.copyWith(
                      color: nameColor,
                      fontStyle: pending ? FontStyle.italic : null,
                    ),
                  ),
                  if (note != null)
                    Text(note, style: t.textTheme.bodySmall?.copyWith(color: c.onSurfaceVariant)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Asks, in a full sentence, before [title] is done; true on yes. The
/// default button is Cancel.
Future<bool> confirmShareAction(BuildContext context, {required String title, required String body}) async {
  final s = S.of(context);
  final error = Theme.of(context).colorScheme.error;
  final ok = await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(
          style: TextButton.styleFrom(foregroundColor: error, minimumSize: const Size(44, 44)),
          onPressed: () => Navigator.pop(dialog, true),
          child: Text(title),
        ),
        TextButton(
          autofocus: true,
          style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
          onPressed: () => Navigator.pop(dialog, false),
          child: Text(s.cancel),
        ),
      ],
    ),
  );
  return ok == true;
}
