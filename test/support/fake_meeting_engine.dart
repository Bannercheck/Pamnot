import 'dart:async';

import 'package:pamnot/features/meetings/meeting_engine.dart';

/// A meeting engine the test drives: it decides what is heard with [emit].
class FakeMeetingEngine implements MeetingEngine {
  FakeMeetingEngine({this.availabilityValue = MeetingAvailability.ready});

  /// What [availability] answers.
  MeetingAvailability availabilityValue;

  /// What [suggestionsAvailable] answers.
  bool suggestionsReady = true;

  /// What [suggest] answers.
  List<MeetingSuggestion> suggestions = const [];

  /// How many times each control method was called.
  int starts = 0, pauses = 0, resumes = 0, stops = 0;

  /// The locale of every [start], in order.
  final List<String> startLocales = [];

  /// Every [suggest] call, as (text, locale), in order.
  final List<(String, String)> suggestCalls = [];

  final _events = StreamController<MeetingEvent>.broadcast(sync: true);

  /// The native side sends [event].
  void emit(MeetingEvent event) => _events.add(event);

  @override
  Stream<MeetingEvent> get events => _events.stream;

  @override
  Future<MeetingAvailability> availability() async => availabilityValue;

  @override
  Future<bool> suggestionsAvailable(String locale) async => suggestionsReady;

  @override
  Future<void> start(String locale) async {
    starts++;
    startLocales.add(locale);
  }

  @override
  Future<void> pause() async => pauses++;

  @override
  Future<void> resume() async => resumes++;

  @override
  Future<void> stop() async => stops++;

  @override
  Future<List<MeetingSuggestion>> suggest(String text, String locale) async {
    suggestCalls.add((text, locale));
    return List.of(suggestions);
  }
}
