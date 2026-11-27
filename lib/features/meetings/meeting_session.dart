import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../l10n/strings.dart';
import 'meeting.dart';
import 'meeting_engine.dart';
import 'meetings_controller.dart';

/// Where a [MeetingSession] is.
enum MeetingPhase { idle, preparing, listening, paused, interrupted, finishing, finished, failed }

/// One listening session: drives the [engine] and writes what it hears to
/// [meetings].
///
/// - The record is begun with the first event the engine sends, so a
///   microphone refusal before anything is heard leaves no record.
/// - Each finished paragraph is written at once; every [checkpoint] of
///   listening the whole document is written again.
/// - [elapsed] counts listening time only.
/// - An interruption pauses listening until the user calls [resume]; nothing
///   resumes on its own.
/// - An engine error keeps the text heard so far, closes the record and ends
///   in [MeetingPhase.failed]. The engine is not started again.
/// - After [limit] of listening the session finishes with
///   [errorCode] 'too_long'.
///
/// Touches neither the voice task capture nor its speech engine.
class MeetingSession extends ChangeNotifier {
  MeetingSession({
    required this.engine,
    required this.meetings,
    required this.strings,
    required this._now,
    this.checkpoint = const Duration(minutes: 30),
    this.limit = const Duration(hours: 4),
  }) : assert(checkpoint > Duration.zero),
       assert(limit > Duration.zero);

  final MeetingEngine engine;
  final MeetingsController meetings;
  final S strings;
  final Duration checkpoint;
  final Duration limit;
  final DateTime Function() _now;

  /// Below this battery level [batteryLow] is true.
  static const lowBattery = 0.20;
  static const _tick = Duration(seconds: 1);

  MeetingPhase _phase = MeetingPhase.idle;
  MeetingAvailability _availability = MeetingAvailability.unsupported;
  String? _meetingId;
  String? _locale;
  String _partial = '';
  double _level = 0;
  bool _batteryLow = false;
  String? _errorCode;

  /// Listening time before the current listening stretch.
  Duration _listened = Duration.zero;

  /// When the current listening stretch began; null unless listening.
  DateTime? _since;
  late Duration _nextCheckpoint = checkpoint;

  StreamSubscription<MeetingEvent>? _events;
  Timer? _ticker;

  /// Paragraph writes in order, so [finish] closes the record after them.
  Future<void> _writes = Future.value();
  bool _disposed = false;

  MeetingPhase get phase => _phase;
  String? get meetingId => _meetingId;

  /// The paragraph being heard.
  String get partial => _partial;

  /// Listening time; paused and interrupted time is not counted.
  Duration get elapsed {
    final since = _since;
    if (since == null) return _listened;
    final d = _now().difference(since);
    return _listened + (d.isNegative ? Duration.zero : d);
  }

  /// The input level, 0..1.
  double get level => _level;
  bool get batteryLow => _batteryLow;

  /// Why listening ended early: an engine error code or 'too_long'.
  String? get errorCode => _errorCode;
  MeetingAvailability get availability => _availability;

  bool get _active =>
      _phase == MeetingPhase.preparing ||
      _phase == MeetingPhase.listening ||
      _phase == MeetingPhase.paused ||
      _phase == MeetingPhase.interrupted;

  /// Reads whether meetings can run here. Asks for no permission.
  Future<void> prepare() async {
    final a = await engine.availability();
    if (_disposed) return;
    _availability = a;
    _notify();
  }

  /// Starts listening in [locale] ('tr-TR' or 'en-US'). Only while idle and
  /// only when the engine is ready; otherwise nothing happens.
  Future<void> start(String locale) async {
    if (_phase != MeetingPhase.idle) return;
    if (_availability != MeetingAvailability.ready) await prepare();
    if (_disposed || _phase != MeetingPhase.idle || _availability != MeetingAvailability.ready) return;
    _locale = locale;
    _phase = MeetingPhase.preparing;
    _events = engine.events.listen(_onEvent);
    _notify();
    try {
      await engine.start(locale);
    } on PlatformException catch (e) {
      await _fail(MeetingError.codes.contains(e.code) ? e.code : 'failed');
    } on MissingPluginException {
      await _fail('failed');
    }
  }

  /// Pauses listening. Only while listening.
  Future<void> pause() async {
    if (_phase != MeetingPhase.listening) return;
    if (!await _control(engine.pause)) return;
    if (_phase != MeetingPhase.listening) return;
    _stopClock();
    _phase = MeetingPhase.paused;
    _notify();
  }

  /// Listens again after [pause] or an interruption.
  Future<void> resume() async {
    if (_phase != MeetingPhase.paused && _phase != MeetingPhase.interrupted) return;
    if (!await _control(engine.resume)) return;
    if (_phase != MeetingPhase.paused && _phase != MeetingPhase.interrupted) return;
    _phase = MeetingPhase.listening;
    _startClock();
    _notify();
  }

  /// Stops listening and closes the record. Returns the saved meeting, or
  /// null when nothing was heard (the empty record is removed) or the
  /// session was not listening.
  Future<Meeting?> finish() async {
    if (!_active) return null;
    _stopClock();
    _phase = MeetingPhase.finishing;
    _notify();
    _stopEvents();
    try {
      await engine.stop();
    } on PlatformException catch (e) {
      debugPrint('Meeting stop failed: ${e.code}');
    } on MissingPluginException {
      // Nothing to stop.
    }
    final meeting = await _close();
    _phase = MeetingPhase.finished;
    _notify();
    return meeting;
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    _stopEvents();
    if (_active) unawaited(engine.stop().catchError((Object _) {}));
    super.dispose();
  }

  void _onEvent(MeetingEvent event) {
    if (!_active) return;
    if (event is MeetingError) {
      unawaited(_fail(event.code));
      return;
    }
    if (_phase == MeetingPhase.preparing) {
      _meetingId = meetings.begin(title: defaultMeetingTitle(strings, _now()), locale: _locale ?? strings.locale).id;
      _phase = MeetingPhase.listening;
      _startClock();
    }
    switch (event) {
      case MeetingPartial(:final text):
        _partial = text;
      case MeetingFinal(:final text, :final start):
        _partial = '';
        _append(MeetingSegment(start: start, text: text));
      case MeetingLevel(:final level):
        _level = level;
      case MeetingBattery(:final level):
        _batteryLow = level < lowBattery;
      case MeetingInterrupted():
        if (_phase == MeetingPhase.listening) {
          _stopClock();
          _phase = MeetingPhase.interrupted;
        }
      case MeetingError():
        break;
    }
    _notify();
  }

  /// The engine stopped with [code]: keep what was heard and close.
  Future<void> _fail(String code) async {
    if (!_active) return;
    _stopClock();
    _errorCode = code;
    _phase = MeetingPhase.finishing;
    _notify();
    _stopEvents();
    await _close();
    _phase = MeetingPhase.failed;
    _notify();
  }

  /// Writes the paragraph being heard, closes the record and returns it;
  /// removes it and returns null when it has no paragraph.
  Future<Meeting?> _close() async {
    final id = _meetingId;
    if (id == null) return null;
    final rest = _partial.trim();
    _partial = '';
    if (rest.isNotEmpty) _append(MeetingSegment(start: elapsed, text: rest));
    await _writes;
    final m = meetings.byId(id);
    if (m == null) return null;
    if (m.segments.isEmpty) {
      meetings.delete(id);
      await meetings.flush();
      return null;
    }
    await meetings.finish(id, elapsed > limit ? limit : elapsed);
    return meetings.byId(id);
  }

  void _append(MeetingSegment s) {
    final id = _meetingId;
    if (id == null || s.text.trim().isEmpty) return;
    _writes = _writes.then((_) => meetings.appendSegment(id, s));
  }

  /// Runs a pause or resume call; false when the engine refused it.
  Future<bool> _control(Future<void> Function() call) async {
    try {
      await call();
      return true;
    } on PlatformException catch (e) {
      debugPrint('Meeting control failed: ${e.code}');
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Stops hearing the engine. The cancel future is not awaited: a broadcast
  /// stream that is never closed may never complete it.
  void _stopEvents() {
    unawaited(_events?.cancel());
    _events = null;
  }

  void _startClock() {
    _since = _now();
    _ticker?.cancel();
    _ticker = Timer.periodic(_tick, (_) => _onTick());
  }

  void _stopClock() {
    _listened = elapsed;
    _since = null;
    _ticker?.cancel();
    _ticker = null;
  }

  void _onTick() {
    final e = elapsed;
    if (e >= limit) {
      _errorCode = 'too_long';
      unawaited(finish());
      return;
    }
    if (e >= _nextCheckpoint) {
      while (_nextCheckpoint <= e) {
        _nextCheckpoint += checkpoint;
      }
      unawaited(meetings.flush());
    }
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }
}
