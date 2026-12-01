import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pamnot/app.dart';
import 'package:pamnot/features/features.dart';
import 'package:pamnot/features/meetings/meeting.dart';
import 'package:pamnot/features/meetings/meeting_engine.dart';
import 'package:pamnot/features/meetings/meeting_listen_page.dart';
import 'package:pamnot/features/meetings/meeting_result_page.dart';
import 'package:pamnot/features/meetings/meeting_widgets.dart';
import 'package:pamnot/features/meetings/meetings_tab.dart';
import 'package:pamnot/l10n/strings.dart';
import 'package:pamnot/models/task_list.dart';
import 'package:pamnot/services/launch_actions.dart';
import 'package:pamnot/ui/common/glass_nav_bar.dart';
import 'package:pamnot/ui/common/soft.dart';
import 'package:pamnot/ui/notes/note_editor_page.dart';
import 'package:pamnot/ui/notes/notes_page.dart';
import 'package:pamnot/ui/voice/voice_capture_page.dart';

import '../support/fake_meeting_engine.dart';
import '../support/fake_speech_engine.dart';
import '../support/voice_harness.dart';

/// Task 18: the Meetings segment of Notes, listening, the result and
/// "Add to plan".
void main() {
  const s = S.tr;
  late VoiceHarness h;
  late Features features;
  late FakeMeetingEngine engine;
  late FakeSpeechEngine speech;

  setUp(() {
    meetingRequests.value = 0;
    voiceRequests.value = null;
    notesSection.value = NotesSection.notes;
  });

  tearDown(() {
    meetingRequests.value = 0;
    voiceRequests.value = null;
    notesSection.value = NotesSection.notes;
  });

  Future<void> boot(
    WidgetTester tester, {
    MeetingAvailability availability = MeetingAvailability.ready,
    Size size = const Size(390, 844),
    double? textScale,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    if (textScale != null) {
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    }
    speech = FakeSpeechEngine();
    h = await VoiceHarness.create(tester, speech: speech);
    engine = FakeMeetingEngine(availabilityValue: availability);
    features = Features(app: h.app, meetingEngine: engine);
    await tester.runAsync(features.meetings.load);
    await tester.pumpWidget(PamnotApp(controller: h.app, features: features));
    await tester.pumpAndSettle();
  }

  Future<void> shutdown(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    features.meetings.dispose();
    await h.dispose(tester);
  }

  Meeting seed(String id, String title, List<String> paragraphs, {DateTime? at}) {
    final start = at ?? DateTime(2026, 11, 22, 14);
    final m = Meeting(
      id: id,
      title: title,
      startedAt: start,
      duration: const Duration(minutes: 42),
      locale: 'tr-TR',
      segments: [
        for (var i = 0; i < paragraphs.length; i++)
          MeetingSegment(start: Duration(seconds: 30 * i), text: paragraphs[i]),
      ],
      updatedAt: start,
    );
    features.meetings.applyRemote([m], const {});
    return m;
  }

  Future<void> openNotes(WidgetTester tester) async {
    await tester.tap(find.descendant(of: find.byType(GlassNavBar), matching: find.text(s.notes)));
    await tester.pumpAndSettle();
  }

  Future<void> openMeetings(WidgetTester tester) async {
    await openNotes(tester);
    await tester.tap(find.byKey(const Key('notes-seg-meetings')));
    await tester.pumpAndSettle();
  }

  Future<void> openResult(WidgetTester tester, String id) async {
    final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
    nav.push(MaterialPageRoute<void>(builder: (_) => MeetingResultPage(meetingId: id)));
    await tester.pumpAndSettle();
  }

  Future<void> startListening(WidgetTester tester) async {
    await openMeetings(tester);
    await tester.tap(find.byKey(const Key('meeting-start')));
    await tester.pumpAndSettle();
  }

  /// Finishes a listening session so its clock stops.
  Future<void> finishListening(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('meeting-finish')));
    await tester.pumpAndSettle();
  }

  testWidgets('Notlar sekmesinde segment Toplantılar\'a geçer; Notlar listesi ve yeni not düğmeleri değişmeden çalışır',
      (tester) async {
    await boot(tester);
    h.app.upsertNote(h.app.draftNote().copyWith(title: 'Alışveriş listesi', body: 'süt'));
    await openNotes(tester);
    expect(find.text('Alışveriş listesi'), findsOneWidget);
    expect(find.text(s.newNote), findsOneWidget);
    expect(find.byType(MeetingsTab), findsNothing);

    await tester.tap(find.byKey(const Key('notes-seg-meetings')));
    await tester.pumpAndSettle();
    expect(find.byType(MeetingsTab), findsOneWidget);
    expect(find.text(s.meetingEmpty), findsOneWidget);
    expect(find.text('Alışveriş listesi'), findsNothing);
    expect(find.text(s.newNote), findsNothing);

    await tester.tap(find.byKey(const Key('notes-seg-notes')));
    await tester.pumpAndSettle();
    expect(find.text('Alışveriş listesi'), findsOneWidget);
    await tester.tap(find.text(s.newNote));
    await tester.pumpAndSettle();
    expect(find.byType(NoteEditorPage), findsOneWidget);
    await shutdown(tester);
  });

  testWidgets('"Dinlemeyi başlat" dinleme sayfasını açar; final olayları paragraf olarak görünür; Bitir sonuç sayfasını açar',
      (tester) async {
    await boot(tester);
    await startListening(tester);
    expect(find.byType(MeetingListenPage), findsOneWidget);
    expect(engine.starts, 1);
    expect(engine.startLocales, ['tr-TR']);
    expect(find.text(s.meetingOnDevice), findsOneWidget);

    engine.emit(const MeetingFinal(text: 'Bütçe konuşuldu', start: Duration.zero));
    engine.emit(const MeetingPartial('ve sonra'));
    await tester.pump();
    expect(find.text('Bütçe konuşuldu'), findsOneWidget);
    expect(find.text('ve sonra'), findsOneWidget);

    await finishListening(tester);
    expect(find.byType(MeetingResultPage), findsOneWidget);
    expect(find.byType(MeetingListenPage), findsNothing);
    final m = features.meetings.meetings.single;
    expect(m.segments.map((x) => x.text), ['Bütçe konuşuldu', 've sonra']);
    expect(engine.stops, 1);
    await shutdown(tester);
  });

  testWidgets('Final fix: canlı bölge yalnız durum etiketini sarar; her saniye değişen süre canlı bölge dışında', (tester) async {
    await boot(tester);
    await startListening(tester);
    final live = find.byWidgetPredicate((w) => w is Semantics && w.properties.liveRegion == true);
    expect(live, findsOneWidget);
    final liveTexts = tester.widgetList<Text>(find.descendant(of: live, matching: find.byType(Text)));
    final elapsed = s.meetingElapsed(meetingClock(Duration.zero));
    expect(liveTexts, hasLength(1));
    expect(liveTexts.single.data, isNot(contains(elapsed)));
    expect(find.text(elapsed), findsOneWidget);
    await finishListening(tester);
    await shutdown(tester);
  });

  testWidgets('needsIos26: düğme görünür, dokununca "iOS 26 gerekir" ve motor çağrılmaz', (tester) async {
    await boot(tester, availability: MeetingAvailability.needsIos26);
    await openMeetings(tester);
    expect(find.byKey(const Key('meeting-start')), findsOneWidget);
    await tester.tap(find.byKey(const Key('meeting-start')));
    await tester.pumpAndSettle();
    expect(find.text(s.meetingNeedsIos26), findsOneWidget);
    expect(find.byType(MeetingListenPage), findsNothing);
    expect(engine.starts, 0);
    await shutdown(tester);
  });

  testWidgets('desteklenmeyen platformda "kullanılamıyor" gösterilir', (tester) async {
    await boot(tester, availability: MeetingAvailability.unsupported);
    await openMeetings(tester);
    await tester.tap(find.byKey(const Key('meeting-start')));
    await tester.pumpAndSettle();
    expect(find.text(s.meetingUnsupported), findsOneWidget);
    expect(engine.starts, 0);
    await shutdown(tester);
  });

  testWidgets('kesinti: uyarı ve Devam et görünür; kendiliğinden devam etmez', (tester) async {
    await boot(tester);
    await startListening(tester);
    engine.emit(const MeetingFinal(text: 'Giriş', start: Duration.zero));
    engine.emit(const MeetingInterrupted());
    await tester.pump();
    expect(find.text(s.meetingInterrupted), findsOneWidget);
    expect(find.byKey(const Key('meeting-resume')), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    expect(engine.resumes, 0);
    await tester.tap(find.byKey(const Key('meeting-resume')));
    await tester.pump();
    expect(engine.resumes, 1);
    expect(find.text(s.meetingInterrupted), findsNothing);
    await finishListening(tester);
    await shutdown(tester);
  });

  testWidgets('pil düşükken uyarı şeridi görünür', (tester) async {
    await boot(tester);
    await startListening(tester);
    expect(find.text(s.meetingBatteryLow), findsNothing);
    engine.emit(const MeetingBattery(0.1));
    await tester.pump();
    final strip = find.byKey(const Key('meeting-battery'));
    expect(strip, findsOneWidget);
    expect(find.descendant(of: strip, matching: find.text(s.meetingBatteryLow)), findsOneWidget);
    expect(find.descendant(of: strip, matching: find.byType(Icon)), findsOneWidget);
    await finishListening(tester);
    await shutdown(tester);
  });

  testWidgets('dinleme dili: varsayılan uygulama dili, seçim ayara yazılır, dinlerken kilitli', (tester) async {
    await boot(tester);
    await openMeetings(tester);
    final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
    nav.push(MaterialPageRoute<void>(builder: (_) => const MeetingListenPage()));
    await tester.pumpAndSettle();
    expect(engine.starts, 0);
    final lang = find.byKey(const Key('meeting-lang'));
    expect(tester.widget<SegmentedButton<String>>(lang).selected, {'tr-TR'});
    await tester.tap(find.descendant(of: lang, matching: find.text(s.english)));
    await tester.pumpAndSettle();
    expect(h.app.settings.meetingLocale, 'en-US');

    await tester.tap(find.byKey(const Key('meeting-listen-start')));
    await tester.pumpAndSettle();
    expect(engine.startLocales, ['en-US']);
    expect(tester.widget<SegmentedButton<String>>(lang).onSelectionChanged, isNull);

    // Back while listening asks: finish or keep listening.
    final back = find.byType(BackButton);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text(s.meetingResume)));
    await tester.pumpAndSettle();
    expect(find.byType(MeetingListenPage), findsOneWidget);
    expect(engine.stops, 0);
    await finishListening(tester);
    await shutdown(tester);
  });

  testWidgets('sonuç: öneri yokken "Önerilen görevler" bölümü yoktur; varken dokununca sayfa önerinin kutusuyla açılır',
      (tester) async {
    await boot(tester);
    seed('m1', 'Haftalık', ['Raporu Ali gönderecek.']);
    engine.suggestions = const [];
    await openResult(tester, 'm1');
    expect(find.text(s.meetingSuggested), findsNothing);
    expect(find.byKey(const Key('meeting-suggestions')), findsNothing);
    Navigator.of(tester.element(find.byType(MeetingResultPage))).pop();
    await tester.pumpAndSettle();

    engine.suggestions = const [MeetingSuggestion(title: 'Raporu gönder', quadrantHint: 'delegate')];
    await openResult(tester, 'm1');
    expect(find.text(s.meetingSuggested), findsOneWidget);
    await tester.tap(find.byKey(const Key('meeting-suggestion-0')));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byKey(const Key('plan-title'))).controller!.text, 'Raporu gönder');
    expect(tester.widget<SoftChip>(find.byKey(const Key('plan-box-delegate'))).selected, isTrue);
    expect(tester.widget<SoftChip>(find.byKey(const Key('plan-box-plan'))).selected, isFalse);
    await shutdown(tester);
  });

  testWidgets('paragrafta "Plana ekle": seçilen liste ve kutuyla görev oluşur, addedTaskIds\'e yazılır', (tester) async {
    await boot(tester);
    seed('m1', 'Haftalık', ['Açılış yapıldı.', 'Sunumu cumaya hazırla.']);
    await openResult(tester, 'm1');
    await tester.tap(find.byKey(const Key('meeting-para-add-1')));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byKey(const Key('plan-title'))).controller!.text, 'Sunumu cumaya hazırla.');

    final list = h.app.lists.last;
    await tester.tap(find.byKey(Key('plan-list-${list.id}')));
    await tester.tap(find.byKey(const Key('plan-box-later')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('plan-save')));
    await tester.pumpAndSettle();

    final task = h.app.tasks.singleWhere((t) => t.title == 'Sunumu cumaya hazırla.');
    expect(task.listId, list.id);
    expect(task.quadrant, Quadrant.later);
    expect(features.meetings.byId('m1')!.addedTaskIds, [task.id]);
    expect(find.text(s.meetingAdded), findsOneWidget);
    await shutdown(tester);
  });

  testWidgets('R10: "Plana ekle" kaydından sonra FakeSpeechEngine ve FakeMeetingEngine start sayaçları değişmez',
      (tester) async {
    await boot(tester);
    seed('m1', 'Haftalık', ['Teklifi gözden geçir.']);
    await openResult(tester, 'm1');
    final speechCalls = List.of(speech.calls);
    final starts = engine.starts;
    await tester.tap(find.byKey(const Key('meeting-para-add-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('plan-save')));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
    expect(h.app.tasks.where((t) => t.title == 'Teklifi gözden geçir.'), hasLength(1));
    expect(speech.calls, speechCalls);
    expect(speech.calls.where((c) => c.startsWith('start')), isEmpty);
    expect(engine.starts, starts);
    expect(find.byType(VoiceCapturePage), findsNothing);
    await shutdown(tester);
  });

  testWidgets('meetingRequests artınca dinleme sayfası açılır ve başlar; voiceRequests etkilenmez', (tester) async {
    await boot(tester);
    meetingRequests.value++;
    await tester.pumpAndSettle();
    expect(find.byType(MeetingListenPage), findsOneWidget);
    expect(engine.starts, 1);
    expect(voiceRequests.value, isNull);
    expect(find.byType(VoiceCapturePage), findsNothing);
    expect(speech.calls.where((c) => c.startsWith('start')), isEmpty);
    expect(notesSection.value, NotesSection.meetings);

    // A second request while the page is open opens nothing more.
    meetingRequests.value++;
    await tester.pumpAndSettle();
    expect(find.byType(MeetingListenPage), findsOneWidget);
    expect(engine.starts, 1);

    // Nothing heard: no record, the page closes.
    await finishListening(tester);
    expect(find.byType(MeetingListenPage), findsNothing);
    expect(features.meetings.meetings, isEmpty);
    expect(find.text(s.meetingNoSpeech), findsOneWidget);
    expect(find.byType(MeetingsTab), findsOneWidget);
    await shutdown(tester);
  });

  testWidgets('F1: sesli görev ekranı açıkken toplantı isteği yok sayılır; toplantı motoru başlamaz', (tester) async {
    await boot(tester);
    voiceRequests.value = VoiceRequest.listen;
    await tester.pumpAndSettle();
    expect(find.byType(VoiceCapturePage), findsOneWidget);
    expect(speech.listening, isTrue);

    meetingRequests.value++;
    await tester.pumpAndSettle();
    expect(find.byType(MeetingListenPage), findsNothing);
    expect(engine.starts, 0);
    expect(notesSection.value, NotesSection.notes);
    await tester.tap(find.byKey(const Key('voice-close')));
    await tester.pumpAndSettle();
    expect(VoiceCapturePage.isOpen, isFalse);
    expect(MeetingListenPage.isOpen, isFalse);
    await shutdown(tester);
  });

  testWidgets('F1: toplantı dinlenirken sesli görev isteği yok sayılır; sesli görev ekranı açılmaz, mikrofon açılmaz', (tester) async {
    await boot(tester);
    meetingRequests.value++;
    await tester.pumpAndSettle();
    expect(find.byType(MeetingListenPage), findsOneWidget);
    expect(engine.starts, 1);

    for (final request in VoiceRequest.values) {
      voiceRequests.value = request;
      await tester.pumpAndSettle();
      expect(voiceRequests.value, isNull);
      expect(find.byType(VoiceCapturePage), findsNothing);
      expect(VoiceCapturePage.isOpen, isFalse);
    }
    expect(speech.calls.where((c) => c.startsWith('start')), isEmpty);
    expect(engine.starts, 1);
    expect(find.byType(MeetingListenPage), findsOneWidget);
    await finishListening(tester);
    expect(MeetingListenPage.isOpen, isFalse);

    // After the meeting screen closes, the voice task flow is unchanged.
    voiceRequests.value = VoiceRequest.listen;
    await tester.pumpAndSettle();
    expect(find.byType(VoiceCapturePage), findsOneWidget);
    expect(speech.listening, isTrue);
    await tester.tap(find.byKey(const Key('voice-close')));
    await tester.pumpAndSettle();
    expect(VoiceCapturePage.isOpen, isFalse);
    await shutdown(tester);
  });

  testWidgets('arama başlık ve transkriptte bulur; silme Geri al ile döner', (tester) async {
    await boot(tester);
    seed('m1', 'Satış toplantısı', ['Hedefler konuşuldu.'], at: DateTime(2026, 11, 20, 10));
    seed('m2', 'Haftalık', ['Bütçe onaylandı.'], at: DateTime(2026, 11, 21, 10));
    await openMeetings(tester);
    expect(find.byKey(const Key('meeting-card-m1')), findsOneWidget);
    expect(find.byKey(const Key('meeting-card-m2')), findsOneWidget);

    await tester.enterText(find.byKey(const Key('meeting-search')), 'butce');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('meeting-card-m1')), findsNothing);
    expect(find.byKey(const Key('meeting-card-m2')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('meeting-search')), 'satış');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('meeting-card-m1')), findsOneWidget);
    expect(find.byKey(const Key('meeting-card-m2')), findsNothing);
    await tester.enterText(find.byKey(const Key('meeting-search')), '');
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('meeting-menu-m2')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(s.meetingDelete));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('meeting-card-m2')), findsNothing);
    expect(features.meetings.byId('m2'), isNull);
    expect(find.text(s.meetingDeleted), findsOneWidget);
    await tester.tap(find.text(s.undo));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('meeting-card-m2')), findsOneWidget);

    // A swipe deletes too.
    await tester.drag(find.byKey(const Key('meeting-card-m1')), const Offset(-500, 0));
    await tester.pumpAndSettle();
    expect(features.meetings.byId('m1'), isNull);
    await tester.tap(find.text(s.undo));
    await tester.pumpAndSettle();
    expect(features.meetings.byId('m1'), isNotNull);

    // A card opens the result.
    await tester.tap(find.byKey(const Key('meeting-card-m1')));
    await tester.pumpAndSettle();
    expect(find.byType(MeetingResultPage), findsOneWidget);
    await shutdown(tester);
  });

  testWidgets('dört ekran: 375 pt ve metin ölçeği 2,0\'da taşma yok; denetimler ≥ 44 pt ve etiketli; Hareketi Azalt\'ta seviye çubuğu animasyonsuz',
      (tester) async {
    await boot(tester, size: const Size(375, 812), textScale: 2.0);
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final handle = tester.ensureSemantics();
    seed('m1', 'Çok uzun bir toplantı başlığı ki iki satıra sarılsın diye yazıldı', [
      'Açılış yapıldı ve gündem okundu.',
      'Sunumu cumaya hazırla.',
    ]);
    engine.suggestions = const [MeetingSuggestion(title: 'Sunumu hazırla', quadrantHint: 'doNow')];

    Future<void> check(String screen) async {
      expect(tester.takeException(), isNull, reason: screen);
      await expectLater(tester, meetsGuideline(iOSTapTargetGuideline), reason: screen);
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline), reason: screen);
    }

    // 1. Meetings tab.
    await openMeetings(tester);
    await check('Toplantılar');

    // 2. Listening.
    await tester.tap(find.byKey(const Key('meeting-start')));
    await tester.pumpAndSettle();
    engine.emit(const MeetingFinal(text: 'Bütçe konuşuldu ve onaylandı.', start: Duration.zero));
    engine.emit(const MeetingLevel(0.7));
    engine.emit(const MeetingBattery(0.1));
    engine.emit(const MeetingInterrupted());
    await tester.pump();
    final bar = tester.widget<AnimatedFractionallySizedBox>(
        find.descendant(of: find.byKey(const Key('meeting-level')), matching: find.byType(AnimatedFractionallySizedBox)));
    expect(bar.duration, Duration.zero);
    await check('Dinleme');
    await tester.tap(find.byKey(const Key('meeting-resume')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('meeting-finish')));
    await tester.pumpAndSettle();

    // 3. Result (the finished meeting).
    expect(find.byType(MeetingResultPage), findsOneWidget);
    Navigator.of(tester.element(find.byType(MeetingResultPage))).pop();
    await tester.pumpAndSettle();
    await openResult(tester, 'm1');
    expect(find.text(s.meetingSuggested), findsOneWidget);
    await check('Sonuç');

    // 4. Add to plan.
    await tester.scrollUntilVisible(find.byKey(const Key('meeting-para-add-0')), 200,
        scrollable: find.descendant(of: find.byType(MeetingResultPage), matching: find.byType(Scrollable)).first);
    await tester.ensureVisible(find.byKey(const Key('meeting-para-add-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('meeting-para-add-0')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('plan-title')), findsOneWidget);
    await check('Plana ekle');
    handle.dispose();
    await shutdown(tester);
  });

  testWidgets('2 000 paragraflı transkriptte kurulan paragraf widget\'ı sayısı 60\'ın altında', (tester) async {
    await boot(tester);
    seed('big', 'Uzun', [for (var i = 0; i < 2000; i++) 'Paragraf $i: konuşma devam ediyor.']);
    engine.suggestionsReady = false;
    await openResult(tester, 'big');
    final para = RegExp(r'^meeting-para-\d+$');
    final built = find
        .byWidgetPredicate((w) => w.key is ValueKey<String> && para.hasMatch((w.key! as ValueKey<String>).value))
        .evaluate()
        .length;
    expect(built, greaterThan(0));
    expect(built, lessThan(60));
    await shutdown(tester);
  });

  testWidgets('canlı transkript tembel kurulur', (tester) async {
    await boot(tester);
    await startListening(tester);
    for (var i = 0; i < 500; i++) {
      engine.emit(MeetingFinal(text: 'Satır $i', start: Duration(seconds: i)));
    }
    await tester.pump();
    final live = RegExp(r'^meeting-live-\d+$');
    final built = find
        .byWidgetPredicate((w) => w.key is ValueKey<String> && live.hasMatch((w.key! as ValueKey<String>).value))
        .evaluate()
        .length;
    expect(built, lessThan(60));
    // The newest paragraph is on screen.
    expect(find.text('Satır 499'), findsOneWidget);
    await finishListening(tester);
    await shutdown(tester);
  });
}
