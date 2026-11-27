import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Whether meeting notes can run on this device.
enum MeetingAvailability { unsupported, needsIos26, ready }

/// What the native transcriber reports while listening.
sealed class MeetingEvent {
  const MeetingEvent();
}

/// The paragraph being heard; replaced by the next one.
class MeetingPartial extends MeetingEvent {
  const MeetingPartial(this.text);
  final String text;
}

/// A finished paragraph, [start] counted from the start of listening.
class MeetingFinal extends MeetingEvent {
  const MeetingFinal({required this.text, required this.start});
  final String text;
  final Duration start;
}

/// The input level, 0..1.
class MeetingLevel extends MeetingEvent {
  const MeetingLevel(this.level);
  final double level;
}

/// The battery level, 0..1.
class MeetingBattery extends MeetingEvent {
  const MeetingBattery(this.level);
  final double level;
}

/// Listening paused itself (a phone call, another app took the audio).
class MeetingInterrupted extends MeetingEvent {
  const MeetingInterrupted();
}

/// Listening stopped: [code] is one of [codes].
class MeetingError extends MeetingEvent {
  const MeetingError(this.code);
  final String code;

  static const codes = {'mic_denied', 'model_unavailable', 'failed'};
}

/// A task the on-device model found in a transcript. Untrusted: it is
/// validated before it is shown.
class MeetingSuggestion {
  const MeetingSuggestion({required this.title, this.dueHint, required this.quadrantHint});
  final String title;
  final String? dueHint;
  final String quadrantHint;
}

/// The native meeting transcriber (ios/Runner/PamnotMeetingPlugin.swift).
abstract class MeetingEngine {
  Future<MeetingAvailability> availability();
  Future<bool> suggestionsAvailable(String locale);
  Stream<MeetingEvent> get events;

  /// [locale] is 'tr-TR' or 'en-US'. Asks for the microphone here, never
  /// earlier.
  Future<void> start(String locale);
  Future<void> pause();
  Future<void> resume();
  Future<void> stop();

  /// The model's raw suggestions for [text]; validated by the caller.
  Future<List<MeetingSuggestion>> suggest(String text, String locale);
}

/// No transcriber on this platform. Calls nothing.
class NoMeetingEngine implements MeetingEngine {
  @override
  Future<MeetingAvailability> availability() async => MeetingAvailability.unsupported;

  @override
  Future<bool> suggestionsAvailable(String locale) async => false;

  @override
  Stream<MeetingEvent> get events => const Stream.empty();

  @override
  Future<void> start(String locale) async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> resume() async {}

  @override
  Future<void> stop() async {}

  @override
  Future<List<MeetingSuggestion>> suggest(String text, String locale) async => const [];
}

/// The iOS bridge over 'app.pamnot/meeting'. Events come back on the same
/// channel as `event` calls: `{type, text?, start?, level?, code?}`.
/// Control methods pass native errors on as [PlatformException].
class MethodChannelMeetingEngine implements MeetingEngine {
  MethodChannelMeetingEngine() {
    _channel.setMethodCallHandler(_onCall);
  }

  static const _channel = MethodChannel('app.pamnot/meeting');

  final _events = StreamController<MeetingEvent>.broadcast();

  Future<Object?> _onCall(MethodCall call) async {
    if (call.method != 'event') throw MissingPluginException();
    final event = parseMeetingEvent(call.arguments);
    if (event != null) _events.add(event);
    return null;
  }

  @override
  Stream<MeetingEvent> get events => _events.stream;

  @override
  Future<MeetingAvailability> availability() async {
    try {
      final name = await _channel.invokeMethod<String>('availability');
      return MeetingAvailability.values.firstWhere((v) => v.name == name,
          orElse: () => MeetingAvailability.unsupported);
    } on PlatformException {
      return MeetingAvailability.unsupported;
    } on MissingPluginException {
      return MeetingAvailability.unsupported;
    }
  }

  @override
  Future<bool> suggestionsAvailable(String locale) async {
    try {
      return await _channel.invokeMethod<bool>('suggestionsAvailable', {'locale': locale}) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> start(String locale) => _channel.invokeMethod<void>('start', {'locale': locale});

  @override
  Future<void> pause() => _channel.invokeMethod<void>('pause');

  @override
  Future<void> resume() => _channel.invokeMethod<void>('resume');

  @override
  Future<void> stop() => _channel.invokeMethod<void>('stop');

  @override
  Future<List<MeetingSuggestion>> suggest(String text, String locale) async {
    final raw = await _channel.invokeMethod<List<Object?>>('suggest', {'text': text, 'locale': locale});
    return [
      for (final item in raw ?? const <Object?>[])
        if (item case {'title': final String title, 'quadrantHint': final String quadrant})
          MeetingSuggestion(
            title: title,
            dueHint: switch (item['dueHint']) { final String hint => hint, _ => null },
            quadrantHint: quadrant,
          ),
    ];
  }
}

/// Reads one `event` call's arguments; null for an unknown type or a
/// missing field. An unknown error code becomes 'failed'.
@visibleForTesting
MeetingEvent? parseMeetingEvent(Object? args) {
  if (args is! Map) return null;
  final text = args['text'];
  final start = args['start'];
  final level = _unit(args['level']);
  final code = args['code'];
  return switch (args['type']) {
    'partial' when text is String => MeetingPartial(text),
    'final' when text is String && start is num && start.isFinite =>
      MeetingFinal(text: text, start: Duration(milliseconds: start < 0 ? 0 : start.toInt())),
    'level' when level != null => MeetingLevel(level),
    'battery' when level != null => MeetingBattery(level),
    'interrupted' => const MeetingInterrupted(),
    'error' when code is String => MeetingError(MeetingError.codes.contains(code) ? code : 'failed'),
    _ => null,
  };
}

/// [v] as a finite number in 0..1, or null.
double? _unit(Object? v) => v is num && v.isFinite ? v.toDouble().clamp(0.0, 1.0) : null;

/// The channel bridge on iOS; [NoMeetingEngine] everywhere else.
MeetingEngine createMeetingEngine() =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS ? MethodChannelMeetingEngine() : NoMeetingEngine();
