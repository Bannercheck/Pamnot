import 'package:flutter/material.dart';

import '../../core/dates.dart';
import '../../l10n/strings.dart';
import '../../models/task.dart';
import '../../models/task_list.dart';
import '../../state/app_controller.dart';
import '../../ui/common/format.dart';
import '../../ui/common/soft.dart';
import 'meeting.dart';

/// "Add to plan": a task from meeting text, with its title, list, box and
/// an optional date and time. Returns the saved task, or null.
///
/// Never opens the microphone: it touches neither the speech engine nor the
/// meeting engine (R10).
Future<TaskItem?> showAddToPlanSheet(BuildContext context, AppController app,
        {required String text, Quadrant? quadrant, DateTime? due, bool hasTime = false}) =>
    showModalBottomSheet<TaskItem>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _AddToPlanSheet(app: app, text: text, quadrant: quadrant, due: due, hasTime: hasTime),
    );

/// The longest task title the sheet keeps.
const _maxTitle = 500;

class _AddToPlanSheet extends StatefulWidget {
  const _AddToPlanSheet({required this.app, required this.text, this.quadrant, this.due, required this.hasTime});

  final AppController app;
  final String text;
  final Quadrant? quadrant;
  final DateTime? due;
  final bool hasTime;

  @override
  State<_AddToPlanSheet> createState() => _AddToPlanSheetState();
}

class _AddToPlanSheetState extends State<_AddToPlanSheet> {
  late final TextEditingController _title;
  late String _listId;
  late Quadrant _quadrant;
  DateTime? _due;
  late bool _hasTime;

  AppController get _app => widget.app;

  @override
  void initState() {
    super.initState();
    // One line: paragraph breaks become spaces.
    final title = widget.text.replaceAll(RegExp(r'\s*[\r\n]+\s*'), ' ').trim();
    _title = TextEditingController(text: clipText(title, _maxTitle));
    _listId = _app.currentListId;
    _due = widget.due;
    _hasTime = widget.due != null && widget.hasTime;
    _quadrant = widget.quadrant ?? _app.defaultQuadrant(due: _due, hasTime: _hasTime);
  }

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  Future<void> _pickDay() async {
    final now = _app.now();
    final d = await showDatePicker(
      context: context,
      initialDate: _due ?? now,
      firstDate: DateTime(now.year - 2),
      lastDate: DateTime(now.year + 10),
    );
    if (d == null || !mounted) return;
    final old = _due;
    setState(() => _due = _hasTime && old != null ? DateTime(d.year, d.month, d.day, old.hour, old.minute) : d);
  }

  Future<void> _pickTime() async {
    final base = _due ?? dateOnly(_app.now());
    final tm = await showTimePicker(
      context: context,
      initialTime: _hasTime ? TimeOfDay.fromDateTime(base) : const TimeOfDay(hour: 9, minute: 0),
    );
    if (tm == null || !mounted) return;
    setState(() {
      _due = DateTime(base.year, base.month, base.day, tm.hour, tm.minute);
      _hasTime = true;
    });
  }

  void _clearDate() => setState(() {
        _due = null;
        _hasTime = false;
      });

  void _save() {
    final title = _title.text.trim();
    if (title.isEmpty) return;
    final task = _app
        .draftTask(due: _due, hasTime: _hasTime, listId: _listId, quadrant: _quadrant)
        .copyWith(title: clipText(title, _maxTitle));
    _app.upsertTask(task);
    Navigator.pop(context, task);
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final t = Theme.of(context);
    final due = _due;
    Widget label(String text) => Padding(
          padding: const EdgeInsets.only(top: 16, bottom: 8),
          child: Text(text, style: t.textTheme.labelLarge?.copyWith(color: t.colorScheme.onSurfaceVariant)),
        );
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: ContentWidth(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(s.meetingAddToPlan, style: t.textTheme.titleLarge),
              const SizedBox(height: 12),
              TextField(
                key: const Key('plan-title'),
                controller: _title,
                minLines: 1,
                maxLines: 4,
                maxLength: _maxTitle,
                decoration: InputDecoration(labelText: s.title, hintText: s.taskTitleHint),
              ),
              label(s.list),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final l in _app.lists)
                    SoftChip(
                      key: Key('plan-list-${l.id}'),
                      label: l.name,
                      selected: l.id == _listId,
                      onTap: () => setState(() => _listId = l.id),
                    ),
                ],
              ),
              label(s.box),
              LayoutBuilder(
                builder: (context, box) {
                  const gap = 8.0;
                  final width = (box.maxWidth - gap) / 2;
                  return Wrap(
                    spacing: gap,
                    runSpacing: gap,
                    children: [
                      for (final q in Quadrant.values)
                        SizedBox(
                          width: width,
                          child: SoftChip(
                            key: Key('plan-box-${q.name}'),
                            label: s.quadrantTitle(q),
                            selected: q == _quadrant,
                            onTap: () => setState(() => _quadrant = q),
                          ),
                        ),
                    ],
                  );
                },
              ),
              label(s.dueDate),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  SoftChip(
                    key: const Key('plan-date'),
                    icon: Icons.event_rounded,
                    label: due == null ? s.noDate : formatWhen(s, due, now: _app.now(), withTime: false),
                    selected: due != null,
                    onTap: _pickDay,
                  ),
                  SoftChip(
                    key: const Key('plan-time'),
                    icon: Icons.schedule_rounded,
                    label: _hasTime && due != null ? hhmm(due) : s.time,
                    selected: _hasTime,
                    onTap: _pickTime,
                  ),
                  if (due != null)
                    SoftChip(
                      key: const Key('plan-clear-date'),
                      icon: Icons.close_rounded,
                      label: s.noDate,
                      onTap: _clearDate,
                    ),
                ],
              ),
              const SizedBox(height: 20),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 12,
                runSpacing: 12,
                children: [
                  TextButton(onPressed: () => Navigator.pop(context), child: Text(s.cancel)),
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _title,
                    builder: (context, value, _) => FilledButton(
                      key: const Key('plan-save'),
                      onPressed: value.text.trim().isEmpty ? null : _save,
                      child: Text(s.save),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
