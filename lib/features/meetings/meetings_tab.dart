import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../l10n/strings.dart';
import '../../ui/common/glass_nav_bar.dart';
import '../../ui/common/soft.dart';
import '../features.dart';
import 'meeting.dart';
import 'meeting_engine.dart';
import 'meeting_listen_page.dart';
import 'meeting_widgets.dart';
import 'meeting_result_page.dart';

/// The Meetings half of the Notes tab, as slivers: search, "Start
/// listening", and a card per meeting (newest first). A card opens the
/// result; a swipe or its menu deletes it, with Undo.
class MeetingsTab extends StatelessWidget {
  const MeetingsTab({super.key});

  @override
  Widget build(BuildContext context) => const _MeetingsSlivers();
}

class _MeetingsSlivers extends StatefulWidget {
  const _MeetingsSlivers();

  @override
  State<_MeetingsSlivers> createState() => _MeetingsSliversState();
}

class _MeetingsSliversState extends State<_MeetingsSlivers> {
  final _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// Opens listening where the device can; otherwise says why. Asks for no
  /// permission here: the microphone is asked for when listening starts.
  Future<void> _start() async {
    final features = Features.of(context);
    final s = S.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final availability = await features.meetingEngine.availability();
    if (!mounted) return;
    if (availability == MeetingAvailability.ready) {
      await MeetingListenPage.open(context, autoStart: true);
      return;
    }
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(availability == MeetingAvailability.needsIos26 ? s.meetingNeedsIos26 : s.meetingUnsupported),
      ));
  }

  void _delete(Meeting m) {
    final meetings = Features.of(context).meetings;
    final s = S.of(context);
    final removed = meetings.delete(m.id);
    if (removed == null) return;
    showUndoSnack(ScaffoldMessenger.of(context), s.meetingDeleted, () => meetings.restore(removed), s.undo);
  }

  void _open(Meeting m) => unawaited(
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => MeetingResultPage(meetingId: m.id))));

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final meetings = Features.of(context).meetings;
    final pad = MediaQuery.sizeOf(context).width < 560 ? 16.0 : 28.0;
    return ListenableBuilder(
      listenable: meetings,
      builder: (context, _) {
        final items = meetings.search(_query);
        return SliverMainAxisGroup(
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(pad, 4, pad, 16),
              sliver: SliverToBoxAdapter(
                child: ContentWidth(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        key: const Key('meeting-search'),
                        controller: _search,
                        onChanged: (v) => setState(() => _query = v),
                        decoration: InputDecoration(
                          hintText: s.meetingSearch,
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
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        key: const Key('meeting-start'),
                        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                        onPressed: () => unawaited(_start()),
                        icon: const Icon(Icons.mic_rounded),
                        label: Text(s.meetingStart),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (items.isEmpty)
              SliverFillRemaining(hasScrollBody: false, child: _Empty(text: _query.isEmpty ? s.meetingEmpty : s.noResults))
            else
              SliverPadding(
                padding: EdgeInsets.fromLTRB(pad, 0, pad, scrollEndSpace(context)),
                sliver: SliverList.builder(
                  itemCount: items.length,
                  itemBuilder: (context, i) {
                    final m = items[i];
                    return Padding(
                      key: ValueKey('meeting-row-${m.id}'),
                      padding: const EdgeInsets.only(bottom: 12),
                      child: ContentWidth(
                        child: Dismissible(
                          key: ValueKey('meeting-dismiss-${m.id}'),
                          direction: DismissDirection.endToStart,
                          background: _DeleteBackground(label: s.meetingDelete),
                          onDismissed: (_) => _delete(m),
                          child: _MeetingCard(
                            key: ValueKey('meeting-card-${m.id}'),
                            meeting: m,
                            onTap: () => _open(m),
                            onDelete: () => _delete(m),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        );
      },
    );
  }
}

class _MeetingCard extends StatelessWidget {
  const _MeetingCard({super.key, required this.meeting, required this.onTap, required this.onDelete});

  final Meeting meeting;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final s = S.of(context);
    final m = meeting;
    final when = DateFormat(s.isTr ? 'd MMM y HH:mm' : 'MMM d, y HH:mm', s.locale).format(m.startedAt);
    final first = m.segments.isEmpty ? null : m.segments.first.text;
    final muted = t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant);
    return SoftCard(
      onTap: onTap,
      padding: const EdgeInsets.fromLTRB(18, 14, 4, 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(m.title, style: t.textTheme.titleMedium, maxLines: 2, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 4),
                Text('$when · ${meetingClock(m.duration)}', style: muted),
                if (first != null) ...[
                  const SizedBox(height: 6),
                  Text(first, style: t.textTheme.bodyMedium, maxLines: 2, overflow: TextOverflow.ellipsis),
                ],
              ],
            ),
          ),
          PopupMenuButton<void>(
            key: ValueKey('meeting-menu-${m.id}'),
            icon: const Icon(Icons.more_vert_rounded),
            itemBuilder: (context) => [
              PopupMenuItem<void>(
                onTap: onDelete,
                child: Row(
                  children: [
                    const Icon(Icons.delete_outline_rounded),
                    const SizedBox(width: 12),
                    Flexible(child: Text(s.meetingDelete)),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DeleteBackground extends StatelessWidget {
  const _DeleteBackground({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Container(
      alignment: AlignmentDirectional.centerEnd,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      decoration: BoxDecoration(color: c.errorContainer, borderRadius: BorderRadius.circular(24)),
      child: Icon(Icons.delete_outline_rounded, color: c.onErrorContainer, semanticLabel: label),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.groups_outlined, size: 48, color: t.colorScheme.onSurfaceVariant),
          const SizedBox(height: 12),
          Text(text, textAlign: TextAlign.center, style: t.textTheme.bodyLarge?.copyWith(color: t.colorScheme.onSurfaceVariant)),
        ],
      ),
    );
  }
}
