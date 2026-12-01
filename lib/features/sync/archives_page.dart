import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/strings.dart';
import '../../state/app_scope.dart';
import '../../ui/common/format.dart';
import '../../ui/common/soft.dart';
import '../features.dart';
import 'sync_archives.dart';

/// The counts of [e] in words: "3 liste · 12 görev".
String archiveSummary(S s, ArchiveEntry e) => s.archiveCounts(
  lists: e.count('lists'),
  tasks: e.count('tasks'),
  notes: e.count('notes'),
  reminders: e.count('reminders'),
  habits: e.count('habits'),
  meetings: e.count('meetings'),
);

/// Settings > iCloud > Archived data: the data an account change kept on
/// this device, each archive with "Restore to this device" and "Delete",
/// both after a confirmation. Nothing here goes to iCloud until restored.
class ArchivesPage extends StatefulWidget {
  const ArchivesPage({super.key});

  @override
  State<ArchivesPage> createState() => _ArchivesPageState();
}

class _ArchivesPageState extends State<ArchivesPage> {
  late final SyncArchives _archives = SyncArchives(AppScope.of(context).store);
  List<ArchiveEntry>? _entries;
  bool _busy = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_entries == null) unawaited(_reload());
  }

  Future<void> _reload() async {
    final entries = await _archives.load();
    if (mounted) setState(() => _entries = entries);
  }

  Future<bool> _ask(String title, String body, String action, {bool danger = false}) async {
    final s = S.of(context);
    final error = Theme.of(context).colorScheme.error;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            style: danger ? TextButton.styleFrom(foregroundColor: error) : null,
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
          FilledButton(autofocus: true, onPressed: () => Navigator.pop(context, false), child: Text(s.cancel)),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _restore(ArchiveEntry e) async {
    final s = S.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final app = AppScope.of(context);
    final meetings = Features.of(context).meetings;
    if (!await _ask(s.archiveRestore, s.archiveRestoreConfirm, s.archiveRestore)) return;
    setState(() => _busy = true);
    try {
      await _archives.restore(e, app, meetings);
      messenger.showSnackBar(SnackBar(content: Text(s.archiveRestored)));
    } catch (err) {
      debugPrint('Archive restore failed: ${err.runtimeType}');
      messenger.showSnackBar(SnackBar(content: Text(s.archiveFailed)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete(ArchiveEntry e) async {
    final s = S.of(context);
    final messenger = ScaffoldMessenger.of(context);
    if (!await _ask(s.delete, s.archiveDeleteConfirm, s.delete, danger: true)) return;
    setState(() => _busy = true);
    try {
      await _archives.delete(e);
      messenger.showSnackBar(SnackBar(content: Text(s.archiveDeleted)));
    } catch (err) {
      debugPrint('Archive delete failed: ${err.runtimeType}');
      messenger.showSnackBar(SnackBar(content: Text(s.syncError)));
    } finally {
      if (mounted) setState(() => _busy = false);
      await _reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final t = Theme.of(context);
    final now = AppScope.of(context).now();
    final muted = t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant);
    final entries = _entries;
    return Scaffold(
      appBar: AppBar(title: Text(s.archivesTitle)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          ContentWidth(
            maxWidth: 680,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(padding: const EdgeInsets.fromLTRB(4, 4, 4, 12), child: Text(s.archivesHint, style: muted)),
                if (entries == null)
                  const SizedBox.shrink()
                else if (entries.isEmpty)
                  Padding(padding: const EdgeInsets.all(4), child: Text(s.archivesEmpty, style: muted))
                else
                  for (final e in entries)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: SoftCard(
                        key: Key('archive-${e.stamp}'),
                        padding: const EdgeInsets.fromLTRB(16, 12, 8, 6),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(formatWhen(s, e.at, now: now), style: t.textTheme.titleSmall),
                            const SizedBox(height: 4),
                            Text(archiveSummary(s, e), style: muted),
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              alignment: WrapAlignment.end,
                              children: [
                                TextButton.icon(
                                  key: Key('archive-delete-${e.stamp}'),
                                  style: TextButton.styleFrom(
                                    minimumSize: const Size(44, 44),
                                    foregroundColor: t.colorScheme.error,
                                  ),
                                  icon: const Icon(Icons.delete_outline_rounded),
                                  label: Text(s.delete),
                                  onPressed: _busy ? null : () => _delete(e),
                                ),
                                FilledButton.tonalIcon(
                                  key: Key('archive-restore-${e.stamp}'),
                                  style: FilledButton.styleFrom(minimumSize: const Size(44, 44)),
                                  icon: const Icon(Icons.settings_backup_restore_rounded),
                                  label: Text(s.archiveRestore),
                                  onPressed: _busy ? null : () => _restore(e),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
