import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/strings.dart';
import '../../state/app_scope.dart';
import '../../ui/common/format.dart';
import '../../ui/common/soft.dart';
import '../features.dart';
import 'conflict_log.dart';
import 'zone_ref.dart';

/// The readable text of a losing version: its title or name, notes or
/// body, subtask titles and meeting paragraphs, one per line.
String conflictText(Map<String, Object?> payload) {
  final lines = <String>[];
  void add(Object? v) {
    if (v is String && v.trim().isNotEmpty) lines.add(v.trim());
  }

  for (final key in const ['title', 'name', 'notes', 'body', 'note']) {
    add(payload[key]);
  }
  for (final key in const ['subtasks', 'segments']) {
    final items = payload[key];
    if (items is! List) continue;
    for (final item in items) {
      if (item is Map) add(item['title'] ?? item['text']);
    }
  }
  return lines.join('\n');
}

String _typeLabel(S s, RecordType type) => switch (type) {
  RecordType.list => s.list,
  RecordType.task => s.task,
  RecordType.note => s.voiceNoteChip,
  RecordType.reminder => s.reminder,
  RecordType.habit => s.habits,
  RecordType.meeting => s.meetings,
};

/// The conflict copies, newest first: kind, date and the losing text, which
/// can be copied but not edited.
class ConflictsPage extends StatelessWidget {
  const ConflictsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final log = Features.of(context).sync.conflicts;
    final s = S.of(context);
    final t = Theme.of(context);
    final muted = t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant);
    return Scaffold(
      appBar: AppBar(title: Text(s.conflictsTitle)),
      body: ListenableBuilder(
        listenable: log,
        builder: (context, _) {
          final now = app.now();
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
            children: [
              ContentWidth(
                maxWidth: 680,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(padding: const EdgeInsets.fromLTRB(4, 4, 4, 12), child: Text(s.conflictsHint, style: muted)),
                    if (log.copies.isEmpty)
                      Padding(padding: const EdgeInsets.all(4), child: Text(s.conflictsEmpty, style: muted))
                    else
                      for (final c in log.copies) _CopyCard(copy: c, now: now),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _CopyCard extends StatelessWidget {
  const _CopyCard({required this.copy, required this.now});

  final ConflictCopy copy;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final t = Theme.of(context);
    final text = conflictText(copy.payload);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: SoftCard(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 12,
              children: [
                Text(_typeLabel(s, copy.type), style: t.textTheme.titleSmall),
                Text(
                  formatWhen(s, copy.at.toLocal(), now: now),
                  style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Padding(padding: const EdgeInsets.only(right: 8), child: Text(text)),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton.icon(
                style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                icon: const Icon(Icons.copy_rounded),
                label: Text(s.conflictCopy),
                onPressed: () => Clipboard.setData(ClipboardData(text: text)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
