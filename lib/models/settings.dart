import 'package:flutter/material.dart' show ThemeMode;

import '../features/calendar/calendar_models.dart' show CalendarViewMode;

enum AppLanguage { system, tr, en }

enum PredictionLanguage { auto, tr, en }

class AppSettings {
  const AppSettings({
    this.language = AppLanguage.system,
    this.themeMode = ThemeMode.system,
    this.prediction = true,
    this.predictionLanguage = PredictionLanguage.auto,
    this.stylusOnly = false,
    this.autoStylusOnly = true,
    this.mondayFirst = true,
    this.seeded = false,
    this.keepVoiceLog = false,
    this.notificationsAsked = false,
    this.lastListId = '',
    this.voiceAutoSave = true,
    this.dailyMotivation = true,
    int motivationMinutes = defaultMotivationMinutes,
    this.showCalendar = false,
    this.hiddenCalendarIds = const [],
    this.guideDone = const [],
    this.guideCardDismissed = false,
    this.voiceUsed = false,
    this.overdueNotice = true,
    this.calendarView = CalendarViewMode.day,
    this.calendarShowPamnot = true,
    String meetingLocale = '',
    this.iCloudSync = true,
    this.assignNotifications = true,
  })  : meetingLocale = meetingLocale == 'tr-TR' || meetingLocale == 'en-US' ? meetingLocale : '',
        motivationMinutes = motivationMinutes < 0 ? 0 : (motivationMinutes > 1439 ? 1439 : motivationMinutes);

  /// 09:00.
  static const defaultMotivationMinutes = 540;

  /// The locales meeting notes can listen in.
  static const meetingLocales = ['tr-TR', 'en-US'];

  /// The steps of the "Shortcuts & Siri" guide, in the order shown.
  static const guideSteps = ['shortcut', 'actionButton', 'backTap', 'outlook'];

  final AppLanguage language;
  final ThemeMode themeMode;

  /// Word suggestions above the keyboard.
  final bool prediction;
  final PredictionLanguage predictionLanguage;

  /// Only a stylus draws; fingers scroll (palm rejection).
  final bool stylusOnly;

  /// Turn [stylusOnly] on the first time an Apple Pencil / stylus is seen.
  final bool autoStylusOnly;
  final bool mondayFirst;

  /// Sample content was created on first launch.
  final bool seeded;

  /// Keep the last recognised voice transcripts on this device (off by default).
  final bool keepVoiceLog;

  /// The notification permission prompt has been shown once already.
  final bool notificationsAsked;

  /// The list used last; '' means the first list.
  final String lastListId;

  /// A voice task with no list picked saves by itself after 8 seconds.
  final bool voiceAutoSave;

  /// A short, gentle line as a notification every day.
  final bool dailyMotivation;

  /// When [dailyMotivation] arrives, in minutes after midnight (0..1439).
  final int motivationMinutes;

  /// Device calendar events appear read-only in Plan (iOS only).
  final bool showCalendar;

  /// Calendars the user turned off in Settings; every other one is shown.
  final List<String> hiddenCalendarIds;

  /// Guide steps marked done, each one of [guideSteps].
  final List<String> guideDone;

  /// The one-time guide card on Today was closed.
  final bool guideCardDismissed;

  /// The first voice capture was made.
  final bool voiceUsed;

  /// One final notification when a task passes its due time.
  final bool overdueNotice;

  /// The calendar view shown last.
  final CalendarViewMode calendarView;

  /// Tasks and reminders appear on the calendar next to the events.
  final bool calendarShowPamnot;

  /// The language meetings are transcribed in, one of [meetingLocales];
  /// '' follows the app's language.
  final String meetingLocale;

  /// Lists, tasks, notes, reminders, habits and meetings sync through iCloud
  /// (iOS only). Settings themselves never sync.
  final bool iCloudSync;

  /// A notification when a task on a shared list is assigned to this user,
  /// and when a task they assigned is completed.
  final bool assignNotifications;

  AppSettings copyWith({
    AppLanguage? language,
    ThemeMode? themeMode,
    bool? prediction,
    PredictionLanguage? predictionLanguage,
    bool? stylusOnly,
    bool? autoStylusOnly,
    bool? mondayFirst,
    bool? seeded,
    bool? keepVoiceLog,
    bool? notificationsAsked,
    String? lastListId,
    bool? voiceAutoSave,
    bool? dailyMotivation,
    int? motivationMinutes,
    bool? showCalendar,
    List<String>? hiddenCalendarIds,
    List<String>? guideDone,
    bool? guideCardDismissed,
    bool? voiceUsed,
    bool? overdueNotice,
    CalendarViewMode? calendarView,
    bool? calendarShowPamnot,
    String? meetingLocale,
    bool? iCloudSync,
    bool? assignNotifications,
  }) =>
      AppSettings(
        language: language ?? this.language,
        themeMode: themeMode ?? this.themeMode,
        prediction: prediction ?? this.prediction,
        predictionLanguage: predictionLanguage ?? this.predictionLanguage,
        stylusOnly: stylusOnly ?? this.stylusOnly,
        autoStylusOnly: autoStylusOnly ?? this.autoStylusOnly,
        mondayFirst: mondayFirst ?? this.mondayFirst,
        seeded: seeded ?? this.seeded,
        keepVoiceLog: keepVoiceLog ?? this.keepVoiceLog,
        notificationsAsked: notificationsAsked ?? this.notificationsAsked,
        lastListId: lastListId ?? this.lastListId,
        voiceAutoSave: voiceAutoSave ?? this.voiceAutoSave,
        dailyMotivation: dailyMotivation ?? this.dailyMotivation,
        motivationMinutes: motivationMinutes ?? this.motivationMinutes,
        showCalendar: showCalendar ?? this.showCalendar,
        hiddenCalendarIds: hiddenCalendarIds ?? this.hiddenCalendarIds,
        guideDone: guideDone ?? this.guideDone,
        guideCardDismissed: guideCardDismissed ?? this.guideCardDismissed,
        voiceUsed: voiceUsed ?? this.voiceUsed,
        overdueNotice: overdueNotice ?? this.overdueNotice,
        calendarView: calendarView ?? this.calendarView,
        calendarShowPamnot: calendarShowPamnot ?? this.calendarShowPamnot,
        meetingLocale: meetingLocale ?? this.meetingLocale,
        iCloudSync: iCloudSync ?? this.iCloudSync,
        assignNotifications: assignNotifications ?? this.assignNotifications,
      );

  Map<String, Object?> toJson() => {
        'language': language.name,
        'themeMode': themeMode.name,
        'prediction': prediction,
        'predictionLanguage': predictionLanguage.name,
        'stylusOnly': stylusOnly,
        'autoStylusOnly': autoStylusOnly,
        'mondayFirst': mondayFirst,
        'seeded': seeded,
        'keepVoiceLog': keepVoiceLog,
        'notificationsAsked': notificationsAsked,
        'lastListId': lastListId,
        'voiceAutoSave': voiceAutoSave,
        'dailyMotivation': dailyMotivation,
        'motivationMinutes': motivationMinutes,
        'showCalendar': showCalendar,
        'hiddenCalendarIds': hiddenCalendarIds,
        'guideDone': guideDone,
        'guideCardDismissed': guideCardDismissed,
        'voiceUsed': voiceUsed,
        'overdueNotice': overdueNotice,
        'calendarView': calendarView.name,
        'calendarShowPamnot': calendarShowPamnot,
        'meetingLocale': meetingLocale,
        'iCloudSync': iCloudSync,
        'assignNotifications': assignNotifications,
      };

  factory AppSettings.fromJson(Map<String, Object?> j) => AppSettings(
        language: AppLanguage.values.firstWhere((v) => v.name == j['language'],
            orElse: () => AppLanguage.system),
        themeMode: ThemeMode.values.firstWhere((v) => v.name == j['themeMode'],
            orElse: () => ThemeMode.system),
        prediction: j['prediction'] != false,
        predictionLanguage: PredictionLanguage.values.firstWhere(
            (v) => v.name == j['predictionLanguage'],
            orElse: () => PredictionLanguage.auto),
        stylusOnly: j['stylusOnly'] == true,
        autoStylusOnly: j['autoStylusOnly'] != false,
        mondayFirst: j['mondayFirst'] != false,
        seeded: j['seeded'] == true,
        keepVoiceLog: j['keepVoiceLog'] == true,
        notificationsAsked: j['notificationsAsked'] == true,
        lastListId: (j['lastListId'] as String?) ?? '',
        voiceAutoSave: j['voiceAutoSave'] != false,
        dailyMotivation: j['dailyMotivation'] != false,
        motivationMinutes: (j['motivationMinutes'] as num?)?.toInt() ?? defaultMotivationMinutes,
        showCalendar: j['showCalendar'] == true,
        hiddenCalendarIds: switch (j['hiddenCalendarIds']) {
          final List<Object?> ids => List.unmodifiable(ids.whereType<String>()),
          _ => const [],
        },
        guideDone: switch (j['guideDone']) {
          // Known steps only, once each, in the stored order.
          final List<Object?> steps => List.unmodifiable(steps.whereType<String>().where(guideSteps.contains).toSet()),
          _ => const [],
        },
        guideCardDismissed: j['guideCardDismissed'] == true,
        voiceUsed: j['voiceUsed'] == true,
        overdueNotice: j['overdueNotice'] != false,
        calendarView: CalendarViewMode.values.firstWhere((v) => v.name == j['calendarView'],
            orElse: () => CalendarViewMode.day),
        calendarShowPamnot: j['calendarShowPamnot'] != false,
        meetingLocale: switch (j['meetingLocale']) { final String l => l, _ => '' },
        iCloudSync: j['iCloudSync'] != false,
        assignNotifications: j['assignNotifications'] != false,
      );
}
