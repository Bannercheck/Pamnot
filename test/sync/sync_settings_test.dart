import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:pamnot/app.dart';
import 'package:pamnot/data/store.dart';
import 'package:pamnot/features/features.dart';
import 'package:pamnot/features/sync/account_prompt.dart';
import 'package:pamnot/features/sync/archives_page.dart';
import 'package:pamnot/features/sync/conflict_log.dart';
import 'package:pamnot/features/sync/conflicts_page.dart';
import 'package:pamnot/features/sync/record_index.dart';
import 'package:pamnot/features/sync/sync_archives.dart';
import 'package:pamnot/features/sync/sync_bridge.dart';
import 'package:pamnot/features/sync/sync_controller.dart';
import 'package:pamnot/features/sync/sync_settings_page.dart';
import 'package:pamnot/features/sync/sync_startup.dart';
import 'package:pamnot/features/sync/zone_ref.dart';
import 'package:pamnot/l10n/strings.dart';
import 'package:pamnot/models/settings.dart';
import 'package:pamnot/models/task.dart';
import 'package:pamnot/services/reminder_scheduler.dart';
import 'package:pamnot/state/app_controller.dart';
import 'package:pamnot/state/app_scope.dart';
import 'package:pamnot/theme/pamnot_theme.dart';
import 'package:pamnot/ui/common/format.dart';
import 'package:pamnot/ui/settings/settings_page.dart';

import '../support/sync_harness.dart';

/// A bridge whose [syncNow] waits until [release] is called.
class _SlowBridge extends LoggingSyncBridge {
  Completer<void>? gate;

  void release() => gate?.complete();

  @override
  Future<void> syncNow() async {
    await super.syncNow();
    final g = gate = Completer<void>();
    await g.future;
  }
}

/// Records the calls the app shell makes on sync.
class _SpySync extends SyncController {
  _SpySync({required super.app, required super.meetings, required super.bridge, required super.index, required super.conflicts});

  bool prompt = false;
  final List<bool> answers = [];

  /// The next answer throws and the question stays.
  bool failNextAnswer = false;
  int resumes = 0, flushes = 0, starts = 0;

  @override
  bool get accountPrompt => prompt;

  void ask() {
    prompt = true;
    notifyListeners();
  }

  @override
  Future<void> answerAccountPrompt({required bool upload}) async {
    answers.add(upload);
    if (failNextAnswer) {
      failNextAnswer = false;
      throw StateError('archive failed');
    }
    prompt = false;
    notifyListeners();
  }

  @override
  Future<void> onResume() async => resumes++;

  @override
  Future<void> flush() async => flushes++;

  @override
  Future<void> start() async => starts++;

  int recoveries = 0;

  @override
  Future<void> recoverLists() async => recoveries++;
}

class _SpyFeatures extends Features {
  _SpyFeatures({required super.app, required super.syncBridge});

  @override
  _SpySync get sync => _spy;

  late final _SpySync _spy = _SpySync(
    app: app,
    meetings: meetings,
    bridge: syncBridge,
    index: RecordIndex(app.store, now: app.now),
    conflicts: ConflictLog(app.store),
  );
}

void main() {
  setUpAll(() => initializeDateFormatting());
  final now = DateTime(2026, 11, 23, 9);
  const tr = S.tr;

  Future<AppController> newApp({bool iCloudSync = true}) async {
    final settings = AppSettings(language: AppLanguage.tr, seeded: true, iCloudSync: iCloudSync);
    final c = AppController(
      store: MemoryStore({'settings': jsonEncode(settings.toJson())}),
      scheduler: NoopScheduler(),
      clock: () => now,
      saveDelay: Duration.zero,
    );
    await c.load();
    return c;
  }

  Future<void> pump(
    WidgetTester tester,
    Features f,
    Widget home, {
    Size size = const Size(390, 844),
    double? textScale,
    ThemeData? theme,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    if (textScale != null) {
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    }
    await tester.pumpWidget(AppScope(
      controller: f.app,
      child: FeaturesScope(
        features: f,
        child: MaterialApp(
          theme: theme ?? PamnotTheme.light(),
          locale: const Locale('tr'),
          supportedLocales: const [Locale('tr'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: home,
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> shutdown(WidgetTester tester, Features f) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
    f.sync.dispose();
    f.app.dispose();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Finder tile(String text) => find.widgetWithText(ListTile, text);

  testWidgets('durum satırı altı durumun her birinde ikon ve yazı gösterir', (tester) async {
    final last = now.subtract(const Duration(minutes: 2)).toUtc();
    final cases = <(bool, BridgeStatus, String, IconData)>[
      (false, const BridgeStatus(account: CloudAccount.available, me: '_me'), tr.syncOff, Icons.cloud_off_outlined),
      (true, const BridgeStatus(account: CloudAccount.noAccount), tr.syncNoAccount, Icons.person_off_outlined),
      (true, const BridgeStatus(account: CloudAccount.available, me: '_me', error: 'quota'), tr.syncStorageFull,
          Icons.cloud_circle_outlined),
      (true, const BridgeStatus(account: CloudAccount.restricted), tr.syncRestricted, Icons.lock_outline_rounded),
      (true, const BridgeStatus(account: CloudAccount.available, me: '_me', error: 'network'), tr.syncError,
          Icons.sync_problem_rounded),
      (true, BridgeStatus(account: CloudAccount.available, me: '_me', lastSync: last, pending: 3),
          tr.syncLast(formatWhen(tr, last.toLocal(), now: now)), Icons.cloud_done_outlined),
    ];
    for (final (on, status, text, icon) in cases) {
      final app = await newApp(iCloudSync: on);
      final f = Features(app: app, syncBridge: LoggingSyncBridge()..statusValue = status);
      await f.meetings.load();
      await f.sync.start();
      await pump(tester, f, const SyncSettingsPage());
      expect(find.text(text), findsOneWidget, reason: text);
      expect(find.widgetWithIcon(ListTile, icon), findsOneWidget, reason: text);
      if (status.pending > 0) expect(find.text(tr.syncPending(3)), findsOneWidget);
      await shutdown(tester, f);
    }
  });

  testWidgets('anahtar kapanınca setEnabled(false) çağrılır ve açıklama görünür; veri silinmez', (tester) async {
    final app = await newApp();
    final bridge = LoggingSyncBridge();
    final f = Features(app: app, syncBridge: bridge);
    app.upsertTask(TaskItem(id: 'a1', title: 'Süt al', createdAt: now));
    await f.meetings.load();
    await f.sync.start();
    await pump(tester, f, const SyncSettingsPage());
    expect(find.text(tr.syncTurnOffInfo), findsNothing);
    expect(find.text(tr.syncEnableHint), findsOneWidget);

    await tap(tester, find.widgetWithText(SwitchListTile, tr.syncEnable));
    expect(bridge.enabledCalls, [false]);
    expect(app.settings.iCloudSync, isFalse);
    expect(f.sync.status.state, SyncState.off);
    expect(find.text(tr.syncTurnOffInfo), findsOneWidget);
    expect(app.tasks.map((t) => t.id), contains('a1'));
    expect(bridge.deletes, 0);
    expect(bridge.calls, isNot(contains('erase')));
    await shutdown(tester, f);
  });

  testWidgets('"Şimdi eşitle" syncNow çağırır; eşitlenirken düğme devre dışı', (tester) async {
    final app = await newApp();
    final bridge = _SlowBridge();
    final f = Features(app: app, syncBridge: bridge);
    await f.meetings.load();
    await f.sync.start();
    await pump(tester, f, const SyncSettingsPage());

    await tester.ensureVisible(tile(tr.syncNow));
    await tester.tap(tile(tr.syncNow));
    await tester.pump();
    expect(bridge.syncNows, 1);
    expect(tester.widget<ListTile>(tile(tr.syncNow)).enabled, isFalse);
    await tester.tap(tile(tr.syncNow), warnIfMissed: false);
    await tester.pump();
    expect(bridge.syncNows, 1);

    bridge.release();
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(tile(tr.syncNow)).enabled, isTrue);
    await shutdown(tester, f);
  });

  testWidgets('bulut verisini silme: onaysız silinmez; Vazgeç hiçbir şey yapmaz; onayla deleteCloudData bir kez çağrılır',
      (tester) async {
    final app = await newApp();
    final bridge = LoggingSyncBridge();
    final f = Features(app: app, syncBridge: bridge);
    await f.meetings.load();
    await f.sync.start();
    await pump(tester, f, const SyncSettingsPage());

    await tap(tester, tile(tr.syncDeleteCloud));
    expect(find.text(tr.syncDeleteCloudConfirm), findsOneWidget);
    expect(bridge.deletes, 0);
    // The default (focused) button is Cancel.
    final cancel = tester.widget<ButtonStyleButton>(find.ancestor(of: find.text(tr.cancel), matching: find.byWidgetPredicate((w) => w is ButtonStyleButton)));
    expect(cancel.autofocus, isTrue);
    await tester.tap(find.text(tr.cancel));
    await tester.pumpAndSettle();
    expect(find.text(tr.syncDeleteCloudConfirm), findsNothing);
    expect(bridge.deletes, 0);

    await tap(tester, tile(tr.syncDeleteCloud));
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(bridge.deletes, 0);

    await tap(tester, tile(tr.syncDeleteCloud));
    await tester.tap(find.widgetWithText(TextButton, tr.delete));
    await tester.pumpAndSettle();
    expect(bridge.deletes, 1);
    expect(app.settings.iCloudSync, isFalse);
    expect(find.text(tr.syncDeleteCloudDone), findsOneWidget);
    await shutdown(tester, f);
  });

  testWidgets('hesap değişimi penceresi: dışına dokunmak kapatmaz; Hayır upload:false, Evet upload:true gönderir',
      (tester) async {
    final app = await newApp();
    final f = _SpyFeatures(app: app, syncBridge: LoggingSyncBridge());
    final key = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: key,
      locale: const Locale('tr'),
      supportedLocales: const [Locale('tr'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      builder: (context, child) => SyncAccountPrompt(sync: f.sync, navigatorKey: key, child: child!),
      home: const Scaffold(body: Text('ana sayfa')),
    ));
    expect(find.text(tr.syncAccountChangedTitle), findsNothing);

    f.sync.ask();
    await tester.pumpAndSettle();
    expect(find.text(tr.syncAccountChangedTitle), findsOneWidget);
    expect(find.text(tr.syncAccountChangedBody), findsOneWidget);
    final no = tester.widget<FilledButton>(find.widgetWithText(FilledButton, tr.no));
    expect(no.autofocus, isTrue);
    // A second notification does not stack a second dialog.
    f.sync.ask();
    await tester.pumpAndSettle();
    expect(find.text(tr.syncAccountChangedTitle), findsOneWidget);

    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(find.text(tr.syncAccountChangedTitle), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text(tr.syncAccountChangedTitle), findsOneWidget);

    await tester.tap(find.text(tr.no));
    await tester.pumpAndSettle();
    expect(f.sync.answers, [false]);
    expect(find.text(tr.syncAccountChangedTitle), findsNothing);
    expect(find.text(tr.syncArchived), findsOneWidget);

    f.sync.ask();
    await tester.pumpAndSettle();
    await tester.tap(find.text(tr.yes));
    await tester.pumpAndSettle();
    expect(f.sync.answers, [false, true]);
    expect(find.text(tr.syncAccountChangedTitle), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    f.sync.dispose();
    app.dispose();
  });

  // Final fix (T24): a failed answer closes the dialog until the next launch.
  testWidgets('hesap sorusunun yanıtı başarısız olursa pencere kapanır; bu oturumda yeniden açılmaz, sonraki açılışta sorulur',
      (tester) async {
    final app = await newApp();
    final f = _SpyFeatures(app: app, syncBridge: LoggingSyncBridge());
    final key = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: key,
      locale: const Locale('tr'),
      supportedLocales: const [Locale('tr'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      builder: (context, child) => SyncAccountPrompt(sync: f.sync, navigatorKey: key, child: child!),
      home: const Scaffold(body: Text('ana sayfa')),
    ));
    f.sync
      ..failNextAnswer = true
      ..ask();
    await tester.pumpAndSettle();
    await tester.tap(find.text(tr.no));
    await tester.pumpAndSettle();
    expect(f.sync.answers, [false]);
    expect(find.text(tr.syncAccountAnswerFailed), findsOneWidget);
    expect(find.text(tr.syncAccountChangedTitle), findsNothing);
    expect(f.sync.accountPrompt, isTrue);
    // Another change of the controller does not bring it back in this session.
    f.sync.ask();
    await tester.pumpAndSettle();
    expect(find.text(tr.syncAccountChangedTitle), findsNothing);

    // The next launch (a new app shell) asks again.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(MaterialApp(
      navigatorKey: key,
      locale: const Locale('tr'),
      supportedLocales: const [Locale('tr'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      builder: (context, child) => SyncAccountPrompt(sync: f.sync, navigatorKey: key, child: child!),
      home: const Scaffold(body: Text('ana sayfa')),
    ));
    await tester.pumpAndSettle();
    expect(find.text(tr.syncAccountChangedTitle), findsOneWidget);
    await tester.tap(find.text(tr.no));
    await tester.pumpAndSettle();
    expect(f.sync.answers, [false, false]);
    expect(find.text(tr.syncAccountChangedTitle), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    f.sync.dispose();
    app.dispose();
  });

  testWidgets('çakışma kopyaları listelenir; "Metni kopyala" panoya yazar; boşken açıklama', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

    final app = await newApp();
    final f = Features(app: app, syncBridge: LoggingSyncBridge());
    await f.meetings.load();
    await f.sync.start();
    await pump(tester, f, const ConflictsPage());
    expect(find.text(tr.conflictsEmpty), findsOneWidget);
    expect(find.text(tr.conflictsHint), findsOneWidget);

    final at = now.toUtc();
    await f.sync.conflicts.add(ConflictCopy(
      key: 'task:a1',
      type: RecordType.task,
      at: at,
      localUpdatedAt: at,
      remoteUpdatedAt: at,
      payload: const {
        'id': 'a1',
        'title': 'Kaybeden başlık',
        'notes': 'Kaybeden not',
        'subtasks': [
          {'id': 's1', 'title': 'Alt adım', 'done': false},
        ],
      },
    ));
    await tester.pumpAndSettle();
    expect(find.text(tr.conflictsEmpty), findsNothing);
    expect(find.text(tr.task), findsOneWidget);
    expect(find.text(formatWhen(tr, at.toLocal(), now: now)), findsOneWidget);
    const text = 'Kaybeden başlık\nKaybeden not\nAlt adım';
    expect(find.text(text), findsOneWidget);
    expect(find.byType(EditableText), findsNothing);

    await tap(tester, find.text(tr.conflictCopy));
    expect(copied, [text]);
    await shutdown(tester, f);
  });

  testWidgets('Final fix (üçüncü dalga F1): liste dosyası okunamadıysa iCloud sayfasında ve Ayarlar\'da bilgi satırı görünür',
      (tester) async {
    final settings = const AppSettings(language: AppLanguage.tr, seeded: true);
    final app = AppController(
      store: MemoryStore({'settings': jsonEncode(settings.toJson()), 'lists': '{"items": ['}),
      scheduler: NoopScheduler(),
      clock: () => now,
      saveDelay: Duration.zero,
    );
    await tester.runAsync(app.load);
    final f = Features(app: app, syncBridge: LoggingSyncBridge(isSupported: false));
    await pump(tester, f, const SyncSettingsPage());
    expect(find.byKey(const Key('lists-rebuilt')), findsOneWidget);
    expect(find.text(S.tr.listsRebuiltNotice), findsOneWidget);
    await pump(tester, f, const SettingsPage());
    await tester.scrollUntilVisible(find.byKey(const Key('lists-rebuilt')), 200);
    expect(find.text(S.tr.listsRebuiltNotice), findsOneWidget);
    expect(S.en.listsRebuiltNotice, 'The lists file could not be read; a backup was kept and the lists were rebuilt.');
    await shutdown(tester, f);
  });

  testWidgets('Final fix (üçüncü dalga F1): liste dosyası okunabildiyse bilgi satırı yok', (tester) async {
    final app = await newApp(iCloudSync: false);
    final f = Features(app: app, syncBridge: LoggingSyncBridge());
    await pump(tester, f, const SyncSettingsPage());
    expect(find.byKey(const Key('lists-rebuilt')), findsNothing);
    await shutdown(tester, f);
  });

  testWidgets('Final fix (F3): iCloud verisi başka cihazdan silindiyse durum açıklaması görünür', (tester) async {
    final app = await newApp(iCloudSync: false);
    final bridge = LoggingSyncBridge();
    final f = Features(app: app, syncBridge: bridge);
    await f.meetings.load();
    app.updateSettings(app.settings.copyWith(iCloudSync: true));
    await f.sync.start();
    bridge.inbox.add(const IncomingBatch(token: 't1', removedZones: ['personal']));
    await f.sync.syncNow();
    await pump(tester, f, const SyncSettingsPage());
    expect(find.byKey(const Key('sync-cloud-removed')), findsOneWidget);
    expect(find.text(tr.syncCloudRemoved), findsOneWidget);
    expect(app.settings.iCloudSync, isFalse);
    await shutdown(tester, f);
  });

  testWidgets('Final fix (F7): arşiv yokken satır yok; varken Arşivlenen veriler sayfası tarih ve sayıları gösterir; geri yükleme ve silme onay ister; 375 pt ve 2,0 ölçekte taşma yok, hedefler ≥ 44 pt',
      (tester) async {
    final app = await newApp();
    final f = Features(app: app, syncBridge: LoggingSyncBridge());
    await f.meetings.load();
    await pump(tester, f, const SyncSettingsPage());
    expect(find.byKey(const Key('sync-archives')), findsNothing);
    await shutdown(tester, f);

    final app2 = await newApp();
    final task = TaskItem(id: 'old1', title: 'Eski hesaptan', createdAt: now, listId: 'work');
    await app2.store.write('archive_20261120100000_tasks', jsonEncode({'items': [task.toJson()]}));
    await SyncArchives(app2.store).add(ArchiveEntry(
      stamp: '20261120100000',
      at: DateTime(2026, 11, 20, 10),
      keys: const ['tasks'],
      counts: const {'tasks': 1, 'lists': 5},
    ));
    final f2 = Features(app: app2, syncBridge: LoggingSyncBridge());
    await f2.meetings.load();
    await pump(tester, f2, const SyncSettingsPage(), size: const Size(375, 812), textScale: 2.0);
    expect(find.byKey(const Key('sync-archives')), findsOneWidget);
    await tap(tester, find.byKey(const Key('sync-archives')));
    expect(find.byType(ArchivesPage), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(find.text(tr.archiveCounts(lists: 5, tasks: 1)), findsOneWidget);
    await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));

    // Restore asks first; Cancel changes nothing.
    await tap(tester, find.byKey(const Key('archive-restore-20261120100000')));
    expect(find.text(tr.archiveRestoreConfirm), findsOneWidget);
    await tester.tap(find.text(tr.cancel));
    await tester.pumpAndSettle();
    expect(app2.tasks.where((t) => t.id == 'old1'), isEmpty);
    await tap(tester, find.byKey(const Key('archive-restore-20261120100000')));
    await tester.tap(find.widgetWithText(TextButton, tr.archiveRestore).last);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(app2.tasks.where((t) => t.id == 'old1'), hasLength(1));

    // Delete asks first.
    await tap(tester, find.byKey(const Key('archive-delete-20261120100000')));
    expect(find.text(tr.archiveDeleteConfirm), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, tr.delete).last);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(find.text(tr.archivesEmpty), findsOneWidget);
    expect(await app2.store.read('archive_20261120100000_tasks'), isNull);
    await shutdown(tester, f2);
  });

  testWidgets('desteklenmeyen platformda anahtar yok, açıklama var', (tester) async {
    final app = await newApp();
    final f = Features(app: app, syncBridge: NoSyncBridge());
    await f.meetings.load();
    await f.sync.start();
    await pump(tester, f, const SyncSettingsPage());
    expect(find.text(tr.syncUnsupported), findsOneWidget);
    expect(find.byType(Switch), findsNothing);
    expect(find.text(tr.syncNow), findsNothing);
    expect(find.text(tr.syncDeleteCloud), findsNothing);
    await shutdown(tester, f);
  });

  testWidgets('sayfa: 375 pt ve metin ölçeği 2,0\'da taşma yok; denetimler ≥ 44 pt ve etiketli; kontrast ≥ 4,5:1',
      (tester) async {
    for (final theme in [PamnotTheme.light(), PamnotTheme.dark()]) {
      final app = await newApp();
      final bridge = LoggingSyncBridge()
        ..statusValue = BridgeStatus(account: CloudAccount.available, me: '_me', lastSync: now.toUtc(), pending: 12);
      final f = Features(app: app, syncBridge: bridge);
      await f.meetings.load();
      await f.sync.start();
      final at = now.toUtc();
      await f.sync.conflicts.add(ConflictCopy(
        key: 'note:n1',
        type: RecordType.note,
        at: at,
        localUpdatedAt: at,
        remoteUpdatedAt: at,
        payload: const {'id': 'n1', 'title': 'Uzun bir not başlığı ki satıra sığmasın', 'body': 'Gövde metni'},
      ));
      for (final page in const [SyncSettingsPage(), ConflictsPage()]) {
        await pump(tester, f, page, size: const Size(375, 812), textScale: 2.0, theme: theme);
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
      }
      await shutdown(tester, f);
    }
  });

  testWidgets('onResume sync.onResume çağırır; ilk kare sync.start beklenmeden çizilir', (tester) async {
    final app = await newApp();
    final f = _SpyFeatures(app: app, syncBridge: LoggingSyncBridge());
    await tester.pumpWidget(PamnotApp(controller: app, features: f));
    await tester.pumpAndSettle();
    expect(f.sync.starts, 0);

    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pump();
    expect(f.sync.flushes, 1);
    for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pump();
    expect(f.sync.resumes, 1);

    // The start waits for the first frame and for the meetings to be read.
    final ready = Completer<bool>();
    final started = startSyncAfterFirstFrame(f.sync, ready.future);
    await tester.idle();
    expect(f.sync.starts, 0);
    tester.binding.scheduleFrame();
    await tester.pump();
    expect(f.sync.starts, 0);
    ready.complete(true);
    await tester.idle();
    await started;
    expect(f.sync.starts, 1);
    expect(f.sync.recoveries, 1);

    // Meetings that could not be read: no start, so nothing is deleted.
    final blocked = startSyncAfterFirstFrame(f.sync, Future.value(false));
    tester.binding.scheduleFrame();
    await tester.pump();
    await blocked;
    expect(f.sync.starts, 1);
    // The lists to recover come back as placeholders all the same (fourth
    // final fix wave F1).
    expect(f.sync.recoveries, 2);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    f.sync.dispose();
    app.dispose();
  });
}
