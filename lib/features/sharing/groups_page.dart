import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/strings.dart';
import '../../ui/common/soft.dart';
import '../features.dart';
import 'groups_store.dart';
import 'share_models.dart';

/// Settings > iCloud > Groups: share groups ("Family") kept on this device.
/// Add, rename and delete (with Undo) a group; add a person from Contacts
/// or from the people of earlier shares. Only the person's name and the
/// chosen e-mail address or phone number are kept.
class GroupsPage extends StatelessWidget {
  const GroupsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final t = Theme.of(context);
    final groups = Features.of(context).groups;
    return Scaffold(
      appBar: AppBar(
        title: Text(s.groups),
        actions: [
          IconButton(
            key: const Key('group-new'),
            tooltip: s.groupNew,
            icon: const Icon(Icons.group_add_outlined),
            onPressed: () async {
              final name = await _askName(context, title: s.groupNew);
              if (name != null) groups.add(name);
            },
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: groups,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
          children: [
            if (groups.groups.isEmpty)
              ContentWidth(
                maxWidth: 680,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(s.groupEmpty, style: t.textTheme.bodyLarge),
                ),
              ),
            for (final g in groups.groups)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: ContentWidth(maxWidth: 680, child: _GroupCard(group: g, store: groups)),
              ),
          ],
        ),
      ),
    );
  }
}

enum _GroupAction { rename, delete }

class _GroupCard extends StatelessWidget {
  const _GroupCard({required this.group, required this.store});

  final ShareGroup group;
  final GroupsStore store;

  Future<void> _onAction(BuildContext context, _GroupAction action) async {
    final s = S.of(context);
    switch (action) {
      case _GroupAction.rename:
        final name = await _askName(context, title: s.edit, initial: group.name);
        if (name != null) store.rename(group.id, name);
      case _GroupAction.delete:
        final gone = group;
        store.remove(gone.id);
        showUndoSnack(ScaffoldMessenger.of(context), s.deleted, () {
          final back = store.add(gone.name);
          for (final m in gone.members) {
            store.addMember(back.id, m);
          }
        }, s.undo);
    }
  }

  Future<void> _addMember(BuildContext context) async {
    final f = Features.of(context);
    final known = [
      for (final m in f.shares.knownPeople())
        if (!group.members.any((g) => _sameContact(g, m))) m,
    ];
    final choice = await showModalBottomSheet<_MemberChoice>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 640),
      builder: (_) => _AddMemberSheet(known: known),
    );
    if (choice == null) return;
    final member = choice.member ?? await f.shareBridge.pickContact();
    if (member == null || group.members.any((g) => _sameContact(g, member))) return;
    store.addMember(group.id, member);
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final t = Theme.of(context);
    final c = t.colorScheme;
    return SoftCard(
      padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(header: true, child: Text(group.name, style: t.textTheme.titleMedium)),
                    Text(
                      s.groupMembers(group.members.length),
                      style: t.textTheme.bodySmall?.copyWith(color: c.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              PopupMenuButton<_GroupAction>(
                key: Key('group-menu-${group.id}'),
                onSelected: (a) => unawaited(_onAction(context, a)),
                itemBuilder: (context) => [
                  PopupMenuItem(
                    value: _GroupAction.rename,
                    child: ListTile(leading: const Icon(Icons.edit_outlined), title: Text(s.edit)),
                  ),
                  PopupMenuItem(
                    value: _GroupAction.delete,
                    child: ListTile(
                      iconColor: c.error,
                      textColor: c.error,
                      leading: const Icon(Icons.delete_outline_rounded),
                      title: Text(s.groupDelete),
                    ),
                  ),
                ],
              ),
            ],
          ),
          for (final m in group.members)
            Padding(
              padding: const EdgeInsets.only(top: 8, right: 12),
              child: Row(
                children: [
                  Icon(Icons.person_outline_rounded, color: c.onSurfaceVariant),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(m.name, style: t.textTheme.bodyLarge),
                        Text(
                          _address(m),
                          style: t.textTheme.bodySmall?.copyWith(color: c.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 4),
          TextButton.icon(
            key: Key('group-add-${group.id}'),
            style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
            onPressed: () => _addMember(context),
            icon: const Icon(Icons.person_add_alt_outlined),
            label: Text(s.groupAddMember),
          ),
        ],
      ),
    );
  }
}

/// The address an invitation goes to: the e-mail, else the phone number.
String _address(GroupMember m) {
  final email = m.email?.trim() ?? '';
  return email.isNotEmpty ? email : (m.phone?.trim() ?? '');
}

/// The same person: the same address, whatever its letter case or spacing.
bool _sameContact(GroupMember a, GroupMember b) {
  String key(GroupMember m) {
    final email = m.email?.trim().toLowerCase() ?? '';
    return email.isNotEmpty ? 'e:$email' : 'p:${(m.phone ?? '').replaceAll(RegExp(r'[^0-9+]'), '')}';
  }

  return key(a) == key(b);
}

/// What the add-person sheet returned: a known person, or (null) Contacts.
class _MemberChoice {
  const _MemberChoice(this.member);

  final GroupMember? member;
}

class _AddMemberSheet extends StatelessWidget {
  const _AddMemberSheet({required this.known});

  final List<GroupMember> known;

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
            child: Semantics(header: true, child: Text(s.groupAddMember, style: t.textTheme.titleLarge)),
          ),
          ListTile(
            key: const Key('group-from-contacts'),
            leading: const Icon(Icons.contacts_outlined),
            title: Text(s.groupFromContacts),
            onTap: () => Navigator.pop(context, const _MemberChoice(null)),
          ),
          if (known.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
              child: Semantics(
                header: true,
                child: Text(
                  s.groupFromShared,
                  style: t.textTheme.labelLarge?.copyWith(color: t.colorScheme.onSurfaceVariant),
                ),
              ),
            ),
            for (final m in known)
              ListTile(
                leading: const Icon(Icons.history_rounded),
                title: Text(m.name),
                subtitle: Text(_address(m)),
                onTap: () => Navigator.pop(context, _MemberChoice(m)),
              ),
          ],
        ],
      ),
    );
  }
}

/// Asks for a group name; null when cancelled. Save is off while the name
/// is blank.
Future<String?> _askName(BuildContext context, {required String title, String initial = ''}) =>
    showDialog<String>(context: context, builder: (_) => _NameDialog(title: title, initial: initial));

class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.title, required this.initial});

  final String title;
  final String initial;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  static const maxName = 40;

  late final _name = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isNotEmpty) Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final blank = _name.text.trim().isEmpty;
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _name,
        autofocus: true,
        maxLength: maxName,
        textCapitalization: TextCapitalization.sentences,
        textInputAction: TextInputAction.done,
        decoration: InputDecoration(labelText: s.groupName),
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) => _save(),
      ),
      actions: [
        TextButton(
          style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
          onPressed: () => Navigator.pop(context),
          child: Text(s.cancel),
        ),
        FilledButton(
          style: FilledButton.styleFrom(minimumSize: const Size(88, 44)),
          onPressed: blank ? null : _save,
          child: Text(s.save),
        ),
      ],
    );
  }
}
