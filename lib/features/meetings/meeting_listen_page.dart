import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/strings.dart';
import '../../models/settings.dart';
import '../../state/app_controller.dart';
import '../../state/app_scope.dart';
import '../../ui/common/soft.dart';
import '../features.dart';
import 'meeting.dart';
import 'meeting_engine.dart';
import 'meeting_result_page.dart';
import 'meeting_session.dart';
import 'meeting_widgets.dart';

/// The listening screen: language, elapsed time, input level, the live
/// transcript, Finish and Pause / Resume.
///
/// Drives its own [MeetingSession]; it never touches the voice task capture
/// or its speech engine. Listening starts on its own only with [autoStart]
/// (the "Listen to Meeting" request and the microphone button of the
/// Meetings tab); otherwise it waits for "Start listening".
class MeetingListenPage extends StatefulWidget {
  const MeetingListenPage({super.key, this.autoStart = false});

  final bool autoStart;

  static bool _open = false;

  /// Whether the page is showing (or being opened).
  static bool get isOpen => _open;

  /// Opens the page unless it is already open.
  static Future<void> open(BuildContext context, {bool autoStart = false}) async {
    if (_open) return;
    _open = true;
    try {
      await Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => MeetingListenPage(autoStart: autoStart)));
    } finally {
      _open = false;
    }
  }

  @override
  State<MeetingListenPage> createState() => _MeetingListenPageState();
}

class _MeetingListenPageState extends State<MeetingListenPage> {
  late final AppController _app;
  late final Features _features;
  late final MeetingSession _session;
  late final Listenable _changes;
  late String _locale;

  /// The availability has been read.
  bool _checked = false;

  /// The page is leaving (Finish was pressed or listening ended).
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    _app = AppScope.of(context);
    _features = Features.of(context);
    final saved = _app.settings.meetingLocale;
    _locale = saved.isNotEmpty ? saved : (_app.isTurkish ? 'tr-TR' : 'en-US');
    _session = MeetingSession(
      engine: _features.meetingEngine,
      meetings: _features.meetings,
      strings: _app.strings,
      now: _app.now,
    )..addListener(_onSession);
    _changes = Listenable.merge([_session, _features.meetings]);
    unawaited(_boot());
  }

  Future<void> _boot() async {
    await _session.prepare();
    if (!mounted) return;
    setState(() => _checked = true);
    if (widget.autoStart) await _session.start(_locale);
  }

  @override
  void dispose() {
    _session
      ..removeListener(_onSession)
      ..dispose();
    super.dispose();
  }

  bool get _active => switch (_session.phase) {
    MeetingPhase.preparing || MeetingPhase.listening || MeetingPhase.paused || MeetingPhase.interrupted => true,
    _ => false,
  };

  /// Listening ended without Finish (an error or the time limit).
  void _onSession() {
    final phase = _session.phase;
    if (_leaving || (phase != MeetingPhase.finished && phase != MeetingPhase.failed)) return;
    _leave(_session.meetingId, _errorText(S.of(context), _session.errorCode));
  }

  Future<void> _finish() async {
    if (_leaving) return;
    _leaving = true;
    final s = S.of(context);
    final m = await _session.finish();
    if (!mounted) return;
    final error = _session.errorCode;
    _leave(m?.id, m == null ? s.meetingNoSpeech : (error == null ? null : _errorText(s, error)));
  }

  /// Opens the result of [meetingId] in place of this page, or closes the
  /// page when nothing was kept; [message] shows on the way.
  void _leave(String? meetingId, String? message) {
    _leaving = true;
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    if (meetingId != null && _features.meetings.byId(meetingId) != null) {
      unawaited(nav.pushReplacement(MaterialPageRoute<void>(builder: (_) => MeetingResultPage(meetingId: meetingId))));
    } else {
      nav.pop();
    }
    if (message != null) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  static String? _errorText(S s, String? code) => switch (code) {
    null => null,
    'mic_denied' => s.meetingMicDenied,
    'model_unavailable' => s.meetingModelFailed,
    'too_long' => s.meetingTooLong,
    _ => s.meetingFailed,
  };

  /// Back while listening: finish, or keep listening.
  Future<void> _confirmLeave() async {
    final s = S.of(context);
    final finish = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(s.meetingListening),
        content: Text(s.meetingOnDevice),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: Text(s.meetingResume)),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: Text(s.meetingFinish)),
        ],
      ),
    );
    if (finish == true && mounted && _active) await _finish();
  }

  void _pickLocale(String locale) {
    setState(() => _locale = locale);
    _app.updateSettings(_app.settings.copyWith(meetingLocale: locale));
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return ListenableBuilder(
      listenable: _changes,
      builder: (context, _) {
        final active = _active;
        return PopScope(
          canPop: !active,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) unawaited(_confirmLeave());
          },
          child: Scaffold(
            appBar: AppBar(title: Text(s.meetings)),
            body: SafeArea(
              child: LayoutBuilder(
                builder: (context, box) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: box.maxHeight * 0.45),
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                        child: ContentWidth(child: _status(s, active)),
                      ),
                    ),
                    Expanded(child: ContentWidth(child: _transcript(context))),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                      child: ContentWidth(child: _controls(s)),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Language, state and elapsed time, level, notes and warnings.
  Widget _status(S s, bool active) {
    final t = Theme.of(context);
    final phase = _session.phase;
    final label = switch (phase) {
      MeetingPhase.preparing => s.meetingPreparing,
      MeetingPhase.listening => s.meetingListening,
      MeetingPhase.paused || MeetingPhase.interrupted => s.meetingPaused,
      _ => null,
    };
    final availability = _session.availability;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(s.meetingLanguage, style: t.textTheme.labelLarge?.copyWith(color: t.colorScheme.onSurfaceVariant)),
        const SizedBox(height: 8),
        SegmentedButton<String>(
          key: const Key('meeting-lang'),
          showSelectedIcon: false,
          segments: [
            ButtonSegment(value: AppSettings.meetingLocales[0], label: Text(s.turkish)),
            ButtonSegment(value: AppSettings.meetingLocales[1], label: Text(s.english)),
          ],
          selected: {_locale},
          // Locked once listening has started.
          onSelectionChanged: phase == MeetingPhase.idle ? (v) => _pickLocale(v.first) : null,
        ),
        const SizedBox(height: 16),
        if (label != null)
          // Only the status is a live region: the elapsed time changes every second and would be
          // read out every second.
          Wrap(
            spacing: 8,
            children: [
              Semantics(liveRegion: true, child: Text(label, style: t.textTheme.titleMedium)),
              Text(s.meetingElapsed(meetingClock(_session.elapsed)), style: t.textTheme.titleMedium),
            ],
          ),
        if (active) ...[
          const SizedBox(height: 12),
          MeetingLevelBar(level: phase == MeetingPhase.listening ? _session.level : 0),
        ],
        if (phase == MeetingPhase.interrupted) ...[
          const SizedBox(height: 12),
          MeetingNotice(
            key: const Key('meeting-interrupted'),
            icon: Icons.pause_circle_outline_rounded,
            text: s.meetingInterrupted,
            onTap: () => unawaited(_session.resume()),
          ),
        ],
        if (_session.batteryLow && active) ...[
          const SizedBox(height: 12),
          MeetingNotice(
            key: const Key('meeting-battery'),
            icon: Icons.battery_alert_rounded,
            text: s.meetingBatteryLow,
          ),
        ],
        if (_checked && phase == MeetingPhase.idle && availability != MeetingAvailability.ready) ...[
          const SizedBox(height: 12),
          MeetingNotice(
            icon: Icons.info_outline_rounded,
            text: availability == MeetingAvailability.needsIos26 ? s.meetingNeedsIos26 : s.meetingUnsupported,
          ),
        ],
        const SizedBox(height: 12),
        Row(
          children: [
            Icon(Icons.lock_outline_rounded, size: 18, color: t.colorScheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                s.meetingOnDevice,
                style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// The paragraphs heard so far, newest at the bottom; built lazily.
  Widget _transcript(BuildContext context) {
    final id = _session.meetingId;
    final segments = (id == null ? null : _features.meetings.byId(id))?.segments ?? const <MeetingSegment>[];
    final partial = _session.partial;
    final extra = partial.isEmpty ? 0 : 1;
    return ListView.builder(
      reverse: true,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      itemCount: segments.length + extra,
      itemBuilder: (context, i) {
        if (i < extra) return LiveParagraph(key: const ValueKey('meeting-partial'), text: partial);
        final index = segments.length - 1 - (i - extra);
        final seg = segments[index];
        return LiveParagraph(key: ValueKey('meeting-live-$index'), start: seg.start, text: seg.text);
      },
    );
  }

  /// Start, or Pause / Resume and Finish.
  Widget _controls(S s) {
    final phase = _session.phase;
    if (phase == MeetingPhase.finishing || phase == MeetingPhase.finished || phase == MeetingPhase.failed) {
      return const Center(child: SizedBox.square(dimension: 44, child: CircularProgressIndicator()));
    }
    if (phase == MeetingPhase.idle) {
      if (!_checked || _session.availability != MeetingAvailability.ready) return const SizedBox.shrink();
      return FilledButton.icon(
        key: const Key('meeting-listen-start'),
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
        onPressed: () => unawaited(_session.start(_locale)),
        icon: const Icon(Icons.mic_rounded),
        label: Text(s.meetingStart),
      );
    }
    final waiting = phase == MeetingPhase.paused || phase == MeetingPhase.interrupted;
    final toggle = waiting
        ? OutlinedButton.icon(
            key: const Key('meeting-resume'),
            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 56)),
            onPressed: () => unawaited(_session.resume()),
            icon: const Icon(Icons.play_arrow_rounded),
            label: Text(s.meetingResume),
          )
        : OutlinedButton.icon(
            key: const Key('meeting-pause'),
            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 56)),
            onPressed: phase == MeetingPhase.listening ? () => unawaited(_session.pause()) : null,
            icon: const Icon(Icons.pause_rounded),
            label: Text(s.meetingPause),
          );
    final finish = FilledButton.icon(
      key: const Key('meeting-finish'),
      style: FilledButton.styleFrom(minimumSize: const Size(0, 56)),
      onPressed: () => unawaited(_finish()),
      icon: const Icon(Icons.stop_rounded),
      label: Text(s.meetingFinish),
    );
    return LayoutBuilder(
      builder: (context, box) {
        // Side by side when both fit; stacked at large text sizes.
        final scale = MediaQuery.textScalerOf(context).scale(1);
        if (box.maxWidth / scale >= 300) {
          return Row(
            children: [
              Expanded(child: toggle),
              const SizedBox(width: 12),
              Expanded(flex: 2, child: finish),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [finish, const SizedBox(height: 12), toggle],
        );
      },
    );
  }
}
