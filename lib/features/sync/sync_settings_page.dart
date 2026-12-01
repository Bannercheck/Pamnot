import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/strings.dart';
import '../../state/app_controller.dart';
import '../../state/app_scope.dart';
import '../../ui/common/format.dart';
import '../../ui/common/soft.dart';
import '../features.dart';
import '../sharing/groups_page.dart';
import 'archives_page.dart';
import 'conflicts_page.dart';
import 'lists_rebuilt_notice.dart';
import 'sync_archives.dart';
import 'sync_controller.dart';

/// The icon and text that sum up [status]; [now] is local time.
({IconData icon, String text}) syncStatusSummary(S s, SyncStatus status, DateTime now) {
  final last = status.lastSync;
  return switch (status.state) {
    SyncState.off => (icon: Icons.cloud_off_outlined, text: s.syncOff),
    SyncState.unsupported => (icon: Icons.cloud_off_outlined, text: s.syncUnsupported),
    SyncState.noAccount => (icon: Icons.person_off_outlined, text: s.syncNoAccount),
    SyncState.restricted => (icon: Icons.lock_outline_rounded, text: s.syncRestricted),
    SyncState.storageFull => (icon: Icons.cloud_circle_outlined, text: s.syncStorageFull),
    SyncState.error => (icon: Icons.sync_problem_rounded, text: s.syncError),
    SyncState.syncing => (icon: Icons.sync_rounded, text: s.syncSyncing),
    SyncState.idle => (
        icon: Icons.cloud_done_outlined,
        text: last == null ? s.syncOn : s.syncLast(formatWhen(s, last.toLocal(), now: now)),
      ),
  };
}

/// Settings > iCloud: the sync status, the switch, "Sync now", the conflict
/// copies, the share groups and deleting the app's data in iCloud.
class SyncSettingsPage extends StatelessWidget {
  const SyncSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context, {Slice.settings});
    final sync = Features.of(context).sync;
    final s = S.of(context);
    final t = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(s.syncTitle)),
      body: ListenableBuilder(
        listenable: Listenable.merge([sync, sync.conflicts]),
        builder: (context, _) {
          final on = app.settings.iCloudSync;
          final children = <Widget>[
            if (listsRebuilt(app)) const ListsRebuiltNotice(),
            if (!sync.bridge.isSupported)
              ListTile(
                leading: const Icon(Icons.cloud_off_outlined),
                title: Text(s.syncUnsupported),
              )
            else ...[
              _StatusTile(status: sync.status, now: app.now()),
              if (sync.cloudDataRemoved)
                ListTile(
                  key: const Key('sync-cloud-removed'),
                  leading: const Icon(Icons.info_outline_rounded),
                  title: Text(s.syncCloudRemoved),
                ),
              SwitchListTile(
                title: Text(s.syncEnable),
                subtitle: Text(s.syncEnableHint),
                value: on,
                onChanged: (v) => unawaited(sync.setEnabled(v)),
              ),
              if (!on)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                  child: Text(
                    s.syncTurnOffInfo,
                    style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant),
                  ),
                ),
              _SyncNowTile(sync: sync, enabled: on),
              ListTile(
                leading: const Icon(Icons.difference_outlined),
                title: Text(s.conflictsTitle),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('${sync.conflicts.copies.length}', style: t.textTheme.titleMedium),
                    const Icon(Icons.chevron_right_rounded),
                  ],
                ),
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ConflictsPage())),
              ),
              ListTile(
                key: const Key('sync-groups'),
                leading: const Icon(Icons.groups_outlined),
                title: Text(s.groups),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const GroupsPage())),
              ),
              const _ArchivesTile(),
              _DeleteCloudTile(sync: sync),
            ],
          ];
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
            children: [
              ContentWidth(
                maxWidth: 680,
                child: SoftCard(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(children: children),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _StatusTile extends StatelessWidget {
  const _StatusTile({required this.status, required this.now});

  final SyncStatus status;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final summary = syncStatusSummary(s, status, now);
    return Semantics(
      liveRegion: true,
      child: ListTile(
        leading: Icon(summary.icon),
        title: Text(summary.text),
        subtitle: status.pending > 0 ? Text(s.syncPending(status.pending)) : null,
      ),
    );
  }
}

/// "Sync now"; off while a round it started runs or sync is syncing.
class _SyncNowTile extends StatefulWidget {
  const _SyncNowTile({required this.sync, required this.enabled});

  final SyncController sync;
  final bool enabled;

  @override
  State<_SyncNowTile> createState() => _SyncNowTileState();
}

class _SyncNowTileState extends State<_SyncNowTile> {
  bool _busy = false;

  Future<void> _run() async {
    setState(() => _busy = true);
    try {
      await widget.sync.syncNow();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final syncing = _busy || widget.sync.status.state == SyncState.syncing;
    return ListTile(
      leading: const Icon(Icons.sync_rounded),
      title: Text(S.of(context).syncNow),
      enabled: widget.enabled && !syncing,
      onTap: _run,
    );
  }
}

/// Deletes the app's data in iCloud after a confirmation whose default
/// button is Cancel.
class _DeleteCloudTile extends StatefulWidget {
  const _DeleteCloudTile({required this.sync});

  final SyncController sync;

  @override
  State<_DeleteCloudTile> createState() => _DeleteCloudTileState();
}

class _DeleteCloudTileState extends State<_DeleteCloudTile> {
  bool _busy = false;

  Future<void> _confirm() async {
    final s = S.of(context);
    final error = Theme.of(context).colorScheme.error;
    final messenger = ScaffoldMessenger.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(s.syncDeleteCloud),
        content: Text(s.syncDeleteCloudConfirm),
        actions: [
          TextButton(
            style: TextButton.styleFrom(foregroundColor: error),
            onPressed: () => Navigator.pop(context, true),
            child: Text(s.delete),
          ),
          FilledButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, false),
            child: Text(s.cancel),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await widget.sync.deleteCloudData();
      messenger.showSnackBar(SnackBar(content: Text(s.syncDeleteCloudDone)));
    } catch (e) {
      debugPrint('Deleting iCloud data failed: ${e.runtimeType}');
      messenger.showSnackBar(SnackBar(content: Text(s.syncError)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final error = Theme.of(context).colorScheme.error;
    return ListTile(
      iconColor: error,
      textColor: error,
      leading: const Icon(Icons.delete_forever_outlined),
      title: Text(S.of(context).syncDeleteCloud),
      enabled: !_busy,
      onTap: _confirm,
    );
  }
}

/// "Archived data", shown only when an account change left an archive here.
class _ArchivesTile extends StatefulWidget {
  const _ArchivesTile();

  @override
  State<_ArchivesTile> createState() => _ArchivesTileState();
}

class _ArchivesTileState extends State<_ArchivesTile> {
  int _count = 0;
  bool _loaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _loaded = true;
      unawaited(_reload());
    }
  }

  Future<void> _reload() async {
    final entries = await SyncArchives(AppScope.of(context).store).load();
    if (mounted) setState(() => _count = entries.length);
  }

  @override
  Widget build(BuildContext context) {
    if (_count == 0) return const SizedBox.shrink();
    final t = Theme.of(context);
    return ListTile(
      key: const Key('sync-archives'),
      leading: const Icon(Icons.inventory_2_outlined),
      title: Text(S.of(context).archivesTitle),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('$_count', style: t.textTheme.titleMedium),
          const Icon(Icons.chevron_right_rounded),
        ],
      ),
      onTap: () async {
        await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ArchivesPage()));
        if (mounted) await _reload();
      },
    );
  }
}
