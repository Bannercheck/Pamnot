import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../l10n/strings.dart';
import '../../models/task_list.dart';
import '../../state/app_controller.dart';
import '../../state/app_scope.dart';
import '../../ui/common/soft.dart';
import '../features.dart';
import 'add_to_plan_sheet.dart';
import 'meeting.dart';
import 'meeting_widgets.dart';
import 'suggestions.dart';

/// A finished meeting: its editable title, duration and transcript, the
/// suggested tasks (only when the on-device model found some), and "Add to
/// plan" on every paragraph and on selected text.
class MeetingResultPage extends StatefulWidget {
  const MeetingResultPage({super.key, required this.meetingId});

  final String meetingId;

  @override
  State<MeetingResultPage> createState() => _MeetingResultPageState();
}

class _MeetingResultPageState extends State<MeetingResultPage> {
  late final AppController _app;
  late final Features _features;
  late final TextEditingController _title;

  /// Null until the model has answered.
  List<TaskSuggestion>? _suggestions;

  /// Suggestions already added to the plan, by index.
  final Set<int> _added = {};

  @override
  void initState() {
    super.initState();
    _app = AppScope.of(context);
    _features = Features.of(context);
    final m = _features.meetings.byId(widget.meetingId);
    _title = TextEditingController(text: m?.title ?? '');
    if (m != null && m.segments.isNotEmpty) {
      unawaited(_suggest(m));
    } else {
      _suggestions = const [];
    }
  }

  Future<void> _suggest(Meeting m) async {
    final list = await suggestTasks(_features.meetingEngine, m, _app.now());
    if (mounted) setState(() => _suggestions = list);
  }

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  /// Opens "Add to plan" with [text]; a saved task is recorded on the
  /// meeting.
  Future<void> _addToPlan(String text, {Quadrant? quadrant, DateTime? due, bool hasTime = false, int? suggestion}) async {
    final s = S.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final task = await showAddToPlanSheet(context, _app, text: text, quadrant: quadrant, due: due, hasTime: hasTime);
    if (task == null) return;
    _features.meetings.markAdded(widget.meetingId, task.id);
    if (mounted && suggestion != null) setState(() => _added.add(suggestion));
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(s.meetingAdded)));
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final t = Theme.of(context);
    final m = _features.meetings.byId(widget.meetingId);
    final pad = MediaQuery.sizeOf(context).width < 560 ? 16.0 : 28.0;
    if (m == null) {
      return Scaffold(appBar: AppBar(), body: Center(child: Text(s.meetingEmpty)));
    }
    final when = DateFormat(s.isTr ? 'd MMM y HH:mm' : 'MMM d, y HH:mm', s.locale).format(m.startedAt);
    final suggestions = _suggestions;
    return Scaffold(
      appBar: AppBar(title: Text(s.meetings)),
      body: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(pad, 8, pad, 0),
            sliver: SliverToBoxAdapter(
              child: ContentWidth(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      key: const Key('meeting-title'),
                      controller: _title,
                      style: t.textTheme.titleLarge,
                      minLines: 1,
                      maxLines: 3,
                      inputFormatters: [LengthLimitingTextInputFormatter(Meeting.maxTitle)],
                      decoration: InputDecoration(labelText: s.meetingTitleHint),
                      onChanged: (v) => _features.meetings.rename(widget.meetingId, v),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '$when · ${meetingClock(m.duration)}',
                      style: t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant),
                    ),
                    if (suggestions == null) ...[
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                          const SizedBox(width: 12),
                          Expanded(child: Text(s.meetingSuggesting, style: t.textTheme.bodyMedium)),
                        ],
                      ),
                    ] else if (suggestions.isNotEmpty)
                      Column(
                        key: const Key('meeting-suggestions'),
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SectionHeader(s.meetingSuggested, icon: Icons.auto_awesome_outlined),
                          for (var i = 0; i < suggestions.length; i++)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: _SuggestionTile(
                                key: Key('meeting-suggestion-$i'),
                                suggestion: suggestions[i],
                                added: _added.contains(i),
                                now: _app.now(),
                                onTap: () => unawaited(_addToPlan(
                                  suggestions[i].title,
                                  quadrant: suggestions[i].quadrant,
                                  due: suggestions[i].due,
                                  hasTime: suggestions[i].hasTime,
                                  suggestion: i,
                                )),
                              ),
                            ),
                        ],
                      ),
                    SectionHeader(s.meetingTranscript),
                  ],
                ),
              ),
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(pad, 0, pad, 32 + MediaQuery.paddingOf(context).bottom),
            sliver: SliverList.builder(
              itemCount: m.segments.length,
              itemBuilder: (context, i) => ContentWidth(
                child: _Paragraph(
                  key: ValueKey('meeting-para-$i'),
                  index: i,
                  segment: m.segments[i],
                  onAdd: (text) => unawaited(_addToPlan(text)),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One suggested task; a tap opens "Add to plan" with its box and date.
class _SuggestionTile extends StatelessWidget {
  const _SuggestionTile({super.key, required this.suggestion, required this.added, required this.now, required this.onTap});

  final TaskSuggestion suggestion;
  final bool added;
  final DateTime now;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final s = S.of(context);
    final due = suggestion.due;
    final details = [
      s.quadrantTitle(suggestion.quadrant),
      if (due != null) DateFormat(suggestion.hasTime ? 'd MMM HH:mm' : 'd MMM', s.locale).format(due),
      if (added) s.meetingAdded,
    ].join(' · ');
    return SoftCard(
      onTap: onTap,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Icon(added ? Icons.check_circle_rounded : Icons.add_task_rounded, color: t.colorScheme.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(suggestion.title, style: t.textTheme.bodyLarge),
                Text(details, style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A transcript paragraph: its time, selectable text with "Add to plan" in
/// the selection menu, and an "Add to plan" button for the whole paragraph.
class _Paragraph extends StatelessWidget {
  const _Paragraph({super.key, required this.index, required this.segment, required this.onAdd});

  final int index;
  final MeetingSegment segment;
  final ValueChanged<String> onAdd;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final s = S.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(meetingClock(segment.start),
                    style: t.textTheme.labelMedium?.copyWith(color: t.colorScheme.onSurfaceVariant)),
                SelectableText(
                  segment.text,
                  style: t.textTheme.bodyLarge,
                  contextMenuBuilder: (context, editable) {
                    final value = editable.textEditingValue;
                    final selected = value.selection.isValid ? value.selection.textInside(value.text).trim() : '';
                    return AdaptiveTextSelectionToolbar.buttonItems(
                      anchors: editable.contextMenuAnchors,
                      buttonItems: [
                        ...editable.contextMenuButtonItems,
                        if (selected.isNotEmpty)
                          ContextMenuButtonItem(
                            label: s.meetingAddToPlan,
                            onPressed: () {
                              ContextMenuController.removeAny();
                              onAdd(selected);
                            },
                          ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
          IconButton(
            key: Key('meeting-para-add-$index'),
            tooltip: s.meetingAddToPlan,
            icon: const Icon(Icons.add_task_rounded),
            onPressed: () => onAdd(segment.text),
          ),
        ],
      ),
    );
  }
}
