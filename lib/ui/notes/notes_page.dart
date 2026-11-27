import 'package:flutter/material.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';

import '../../features/meetings/meetings_tab.dart';
import '../../l10n/strings.dart';
import '../../models/note.dart';
import '../../state/app_controller.dart';
import '../../state/app_scope.dart';
import '../common/glass.dart';
import '../common/glass_nav_bar.dart';
import '../common/page_header.dart';
import '../common/soft.dart';
import 'note_card.dart';
import 'note_editor_page.dart';

/// The two halves of the Notes tab.
enum NotesSection { notes, meetings }

/// Which half the Notes tab shows. The "Listen to Meeting" request switches
/// it to [NotesSection.meetings].
final notesSection = ValueNotifier<NotesSection>(NotesSection.notes);

class NotesPage extends StatefulWidget {
  const NotesPage({super.key});

  @override
  State<NotesPage> createState() => _NotesPageState();
}

class _NotesPageState extends State<NotesPage> {
  final _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context, {Slice.notes});
    final s = S.of(context);
    final notes = app.sortedNotes(query: _query);
    final now = app.now();
    return ValueListenableBuilder<NotesSection>(
      valueListenable: notesSection,
      builder: (context, section, _) {
        final meetings = section == NotesSection.meetings;
        return Scaffold(
          floatingActionButton: meetings ? null : NewNoteButtons(app: app),
          body: LayoutBuilder(builder: (context, c) {
            final columns = c.maxWidth < 560 ? 2 : c.maxWidth < 900 ? 3 : c.maxWidth < 1300 ? 4 : 5;
            final pad = c.maxWidth < 560 ? 16.0 : 28.0;
            return CustomScrollView(
              slivers: [
                PageHeader(title: s.notes),
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(pad, 4, pad, 12),
                  sliver: SliverToBoxAdapter(child: _SectionSwitch(section: section)),
                ),
                if (meetings)
                  const MeetingsTab()
                else ...[
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(pad, 4, pad, 16),
                    sliver: SliverToBoxAdapter(
                      child: TextField(
                        controller: _search,
                        onChanged: (v) => setState(() => _query = v),
                        decoration: InputDecoration(
                          hintText: s.searchNotes,
                          prefixIcon: const Icon(Icons.search_rounded),
                          suffixIcon: _query.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: s.clearSearch,
                                  icon: const Icon(Icons.close_rounded),
                                  onPressed: () => setState(() {
                                    _search.clear();
                                    _query = '';
                                  }),
                                ),
                        ),
                      ),
                    ),
                  ),
                  if (notes.isEmpty)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: EmptyState(
                          emoji: _query.isEmpty ? '📝' : '🔍', text: _query.isEmpty ? s.noNotes : s.noResults),
                    )
                  else
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(pad, 0, pad, scrollEndSpace(context)),
                      sliver: SliverMasonryGrid.count(
                        crossAxisCount: columns,
                        mainAxisSpacing: 14,
                        crossAxisSpacing: 14,
                        childCount: notes.length,
                        itemBuilder: (context, i) {
                          final n = notes[i];
                          return NoteCard(
                            key: ValueKey(n.id),
                            note: n,
                            now: now,
                            onTap: () => NoteEditorPage.open(context, n),
                            onLongPress: () => showNoteActions(context, app, n),
                          );
                        },
                      ),
                    ),
                ],
              ],
            );
          }),
        );
      },
    );
  }
}

/// "Notes · Meetings" on glass, under the page title.
class _SectionSwitch extends StatelessWidget {
  const _SectionSwitch({required this.section});

  final NotesSection section;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return ContentWidth(
      child: Center(
        child: GlassPanel(
          radius: 20,
          padding: const EdgeInsets.all(4),
          child: SegmentedButton<NotesSection>(
            key: const Key('notes-segment'),
            showSelectedIcon: false,
            segments: [
              ButtonSegment(
                value: NotesSection.notes,
                icon: const Icon(Icons.sticky_note_2_outlined),
                label: Text(s.notesSegment, key: const Key('notes-seg-notes')),
              ),
              ButtonSegment(
                value: NotesSection.meetings,
                icon: const Icon(Icons.groups_outlined),
                label: Text(s.meetings, key: const Key('notes-seg-meetings')),
              ),
            ],
            selected: {section},
            onSelectionChanged: (v) => notesSection.value = v.first,
          ),
        ),
      ),
    );
  }
}

class NewNoteButtons extends StatelessWidget {
  const NewNoteButtons({super.key, required this.app});

  final AppController app;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        FloatingActionButton.small(
          heroTag: 'ink-note',
          tooltip: s.newHandwriting,
          backgroundColor: Theme.of(context).colorScheme.secondaryContainer,
          foregroundColor: Theme.of(context).colorScheme.onSecondaryContainer,
          onPressed: () => NoteEditorPage.open(context, app.draftNote(handwriting: true), ink: true),
          child: const Icon(Icons.draw_rounded),
        ),
        const SizedBox(height: 12),
        FloatingActionButton.extended(
          heroTag: 'text-note',
          onPressed: () => NoteEditorPage.open(context, app.draftNote()),
          icon: const Icon(Icons.add_rounded),
          label: Text(s.newNote),
        ),
      ],
    );
  }
}

Future<void> showNoteActions(BuildContext context, AppController app, Note n) {
  final s = S.of(context);
  final messenger = ScaffoldMessenger.of(context);
  return showModalBottomSheet<void>(
    context: context,
    builder: (sheet) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(
              leading: Icon(n.pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined),
              title: Text(n.pinned ? s.unpin : s.pin),
              onTap: () {
                final unpinning = n.pinned;
                app.togglePin(n.id);
                Navigator.pop(sheet);
                if (unpinning) {
                  // Undo pins again only if the note still exists and is
                  // still unpinned; a deleted note is left alone.
                  showUndoSnack(messenger, s.unpinned, () {
                    final current = app.noteById(n.id);
                    if (current != null && !current.pinned) app.togglePin(n.id);
                  }, s.undo);
                }
              },
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: PastelPicker(
                selected: n.colorIndex,
                onChanged: (i) {
                  app.upsertNote(n.copyWith(colorIndex: i));
                  Navigator.pop(sheet);
                },
              ),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded),
              title: Text(s.delete),
              onTap: () {
                Navigator.pop(sheet);
                final removed = app.deleteNote(n.id);
                if (removed != null) {
                  messenger.hideCurrentSnackBar();
                  messenger.showSnackBar(SnackBar(
                    content: Text(s.deleted),
                    action: SnackBarAction(label: s.undo, onPressed: () => app.restoreNote(removed)),
                  ));
                }
              },
            ),
          ],
        ),
      ),
    ),
  );
}
