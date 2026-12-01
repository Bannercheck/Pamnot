import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pamnot/data/store.dart';
import 'package:pamnot/features/features.dart';
import 'package:pamnot/features/sharing/assignee_avatar.dart';
import 'package:pamnot/features/sharing/matrix_filter.dart';
import 'package:pamnot/features/sharing/share_models.dart';
import 'package:pamnot/l10n/strings.dart';
import 'package:pamnot/models/settings.dart';
import 'package:pamnot/models/task.dart';
import 'package:pamnot/models/task_list.dart';
import 'package:pamnot/services/reminder_scheduler.dart';
import 'package:pamnot/state/app_controller.dart';
import 'package:pamnot/state/app_scope.dart';
import 'package:pamnot/theme/pamnot_theme.dart';
import 'package:pamnot/ui/matrix/matrix_page.dart';
import 'package:pamnot/ui/settings/settings_page.dart';
import 'package:pamnot/ui/tasks/task_editor.dart';

import '../support/contrast.dart';
import '../support/fake_share_bridge.dart';
import '../support/fake_sync_bridge.dart';
import '../support/matrix_harness.dart' show dragCard, matrixNow;

const me = 'u-me';
const tr = S(true);
const meP = Participant(id: me, name: 'Deniz Kaya', status: ParticipantStatus.accepted, isOwner: true, isMe: true);
const ayse = Participant(id: 'u-ayse', name: 'Ayşe Yılmaz', status: ParticipantStatus.accepted);
const can = Participant(id: '', name: 'Can Demir', status: ParticipantStatus.pending);

void main() {
  late AppController c;
  late Features f;
  late NoopScheduler scheduler;

  setUp(() => assignedToMeOnly.value = false);

  /// The app with the "work" list shared with Ayşe (accepted) and Can
  /// (pending); this device's user is [me].
  Future<void> boot(WidgetTester tester) async {
    scheduler = NoopScheduler();
    c = AppController(
      store: MemoryStore({
        'settings': jsonEncode(const AppSettings(language: AppLanguage.tr, seeded: true, iCloudSync: false).toJson()),
        'sync_state': jsonEncode({'v': 1, 'me': me}),
      }),
      scheduler: scheduler,
      clock: () => matrixNow,
      saveDelay: Duration.zero,
    );
    final share = FakeShareBridge()..participantsValue = const [meP, ayse, can];
    f = Features(app: c, syncBridge: FakeSyncBridge(), shareBridge: share);
    await tester.runAsync(() async {
      await c.load();
      await f.meetings.load();
      await f.sync.start();
      await f.shares.refresh('work');
    });
    expect(f.shares.me, me);
    expect(f.shares.isShared('work'), isTrue);
    expect(f.shares.isShared(TaskList.personalId), isFalse);
  }

  Future<void> shutdown(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    f.shares.dispose();
    f.sync.dispose();
    c.dispose();
  }

  TaskItem add(String id, {String listId = 'work', String? assignee, Quadrant q = Quadrant.plan}) {
    final d = c.draftTask(listId: listId, quadrant: q);
    final t = TaskItem(
      id: id,
      title: 'Görev $id',
      createdAt: d.createdAt,
      listId: listId,
      quadrant: q,
      order: d.order,
      assigneeId: assignee,
      assignedBy: assignee == null ? null : me,
    );
    c.upsertTask(t);
    return t;
  }

  TaskItem task(String id) => c.tasks.firstWhere((t) => t.id == id);

  Future<void> pump(
    WidgetTester tester,
    Widget home, {
    Size size = const Size(390, 844),
    double textScale = 1,
    ThemeMode theme = ThemeMode.light,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      AppScope(
        controller: c,
        child: FeaturesScope(
          features: f,
          child: MaterialApp(
            theme: PamnotTheme.light(),
            darkTheme: PamnotTheme.dark(),
            themeMode: theme,
            locale: const Locale('tr'),
            supportedLocales: const [Locale('tr'), Locale('en')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
            home: home,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Opens the editor of [t] from a plain page.
  Future<void> openEditor(
    WidgetTester tester,
    TaskItem t, {
    Size size = const Size(390, 844),
    double textScale = 1,
  }) async {
    await pump(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: TextButton(onPressed: () => showTaskEditor(context, c, task(t.id)), child: const Text('aç')),
          ),
        ),
      ),
      size: size,
      textScale: textScale,
    );
    await tester.tap(find.text('aç'));
    await tester.pumpAndSettle();
  }

  Future<void> tapVisible(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> save(WidgetTester tester) async {
    await tester.tap(find.text(tr.save));
    await tester.pumpAndSettle();
  }

  testWidgets('paylaşımsız listede "Atanan kişi" yok; paylaşımlıda "Kimse" + kabul edenler var', (tester) async {
    await boot(tester);
    final mine = add('p1', listId: TaskList.personalId);
    await openEditor(tester, mine);
    expect(find.text(tr.assignee), findsNothing);
    expect(find.byKey(const Key('assignee-none')), findsNothing);
    await save(tester);

    final shared = add('w1');
    await openEditor(tester, shared);
    await tester.ensureVisible(find.byKey(const Key('assignee-none')));
    expect(find.text(tr.assignee), findsOneWidget);
    expect(find.text(tr.assigneeNone), findsOneWidget);
    expect(find.byKey(const Key('assignee-u-ayse')), findsOneWidget);
    expect(find.byKey(const Key('assignee-$me')), findsOneWidget);
    expect(find.text('Ayşe Yılmaz'), findsOneWidget);
    expect(find.text('Deniz Kaya'), findsOneWidget);
    // Not assigned yet: "No one" is the choice.
    expect(tester.widget<ChoiceChip>(find.byKey(const Key('assignee-none'))).selected, isTrue);
    await shutdown(tester);
  });

  testWidgets('bekleyen davetli soluk, etiketli ve seçilemez', (tester) async {
    await boot(tester);
    final t = add('w1');
    await openEditor(tester, t);
    final pending = find.byKey(const Key('assignee-pending-0'));
    await tester.ensureVisible(pending);
    await tester.pumpAndSettle();
    expect(find.descendant(of: pending, matching: find.textContaining('Can Demir')), findsOneWidget);
    expect(find.descendant(of: pending, matching: find.textContaining(tr.sharePending)), findsOneWidget);
    final chip = tester.widget<ChoiceChip>(pending);
    expect(chip.onSelected, isNull);
    expect(chip.isEnabled, isFalse);
    await tester.tap(pending, warnIfMissed: false);
    await tester.pumpAndSettle();
    await save(tester);
    expect(task('w1').assigneeId, isNull);
    await shutdown(tester);
  });

  testWidgets('kişi seçilince assigneeId ve assignedBy yazılır; "Kimse" ikisini de siler', (tester) async {
    await boot(tester);
    final t = add('w1');
    await openEditor(tester, t);
    await tapVisible(tester, find.byKey(const Key('assignee-u-ayse')));
    expect(tester.widget<ChoiceChip>(find.byKey(const Key('assignee-u-ayse'))).selected, isTrue);
    await save(tester);
    expect(task('w1').assigneeId, 'u-ayse');
    expect(task('w1').assignedBy, me);

    await openEditor(tester, t);
    await tapVisible(tester, find.byKey(const Key('assignee-none')));
    await save(tester);
    expect(task('w1').assigneeId, isNull);
    expect(task('w1').assignedBy, isNull);
    await shutdown(tester);
  });

  testWidgets('görev paylaşımsız listeye taşınınca atama temizlenir', (tester) async {
    await boot(tester);
    final t = add('w1', assignee: 'u-ayse');
    await openEditor(tester, t);
    await tapVisible(tester, find.byKey(const Key('editor-list-${TaskList.personalId}')));
    // The picker goes with the shared list.
    expect(find.byKey(const Key('assignee-none')), findsNothing);
    await save(tester);
    expect(task('w1').listId, TaskList.personalId);
    expect(task('w1').assigneeId, isNull);
    expect(task('w1').assignedBy, isNull);

    // Moving between shared lists and back keeps nothing stale either: a
    // shared task moved away from its list from the card menu.
    final u = add('w2', assignee: 'u-ayse');
    c.selectList('work');
    await pump(tester, const MatrixPage());
    final card = find.byKey(const Key('matrix-card-w2'));
    final g = await tester.startGesture(tester.getCenter(card));
    await tester.pump(const Duration(milliseconds: 600));
    await g.up();
    await tester.pumpAndSettle();
    await tester.tap(find.text(tr.moveToList));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('move-to-${TaskList.personalId}')));
    await tester.pumpAndSettle();
    expect(task(u.id).listId, TaskList.personalId);
    expect(task(u.id).assigneeId, isNull);
    expect(task(u.id).assignedBy, isNull);
    await shutdown(tester);
  });

  testWidgets('kartta avatar baş harfleri gösterir ve "Atanan: Ayşe" diye okunur; kontrast ≥ 4,5:1 (açık ve koyu)', (
    tester,
  ) async {
    await boot(tester);
    add('w1', assignee: 'u-ayse');
    add('w2', assignee: 'u-gone');
    add('w3');
    c.selectList('work');
    // Every participant colour carries the initials at 4.5:1 or more.
    for (final p in pastels) {
      expect(contrast(AssigneeAvatar.ink, p.accent), greaterThanOrEqualTo(4.5), reason: p.name);
    }
    for (final theme in [ThemeMode.light, ThemeMode.dark]) {
      await pump(tester, const MatrixPage(), theme: theme);
      final card = find.byKey(const Key('matrix-card-w1'));
      final avatar = find.descendant(of: card, matching: find.byType(AssigneeAvatar));
      expect(avatar, findsOneWidget);
      expect(find.descendant(of: avatar, matching: find.text('AY')), findsOneWidget);
      final handle = tester.ensureSemantics();
      expect(find.bySemanticsLabel(RegExp(RegExp.escape(tr.assignedTo('Ayşe Yılmaz')))), findsOneWidget);
      handle.dispose();
      final text = tester.widget<Text>(find.descendant(of: avatar, matching: find.text('AY')));
      final box = tester.widget<Container>(find.descendant(of: avatar, matching: find.byType(Container)).first);
      final bg = (box.decoration! as BoxDecoration).color!;
      expect(bg, pastels[ayse.colorIndex].accent);
      expect(contrast(text.style!.color!, bg), greaterThanOrEqualTo(4.5));

      // Someone no longer in the list: a neutral person icon, no initials.
      final gone = find.byKey(const Key('matrix-card-w2'));
      expect(find.descendant(of: gone, matching: find.byType(AssigneeAvatar)), findsNothing);
      expect(find.descendant(of: gone, matching: find.byIcon(Icons.person_outline_rounded)), findsOneWidget);
      // Not assigned: nothing.
      final none = find.byKey(const Key('matrix-card-w3'));
      expect(find.descendant(of: none, matching: find.byType(AssigneeAvatar)), findsNothing);
      expect(find.descendant(of: none, matching: find.byIcon(Icons.person_outline_rounded)), findsNothing);
    }
    await shutdown(tester);
  });

  testWidgets(
    '"Bana atananlar" yalnız paylaşımlı listede görünür; açılınca yalnız bana atananlar kalır; liste değişince kapanır',
    (tester) async {
      await boot(tester);
      add('a', assignee: 'u-ayse');
      add('m1', assignee: me);
      add('n');
      add('m2', assignee: me);
      add('p', listId: TaskList.personalId);
      c.selectList(TaskList.personalId);
      // Tall enough for the four cards of one box.
      await pump(tester, const MatrixPage(), size: const Size(390, 1200));
      final chip = find.byKey(const Key('assigned-to-me'));
      expect(chip, findsNothing);

      await tester.tap(find.byKey(const Key('list-tab-work')));
      await tester.pumpAndSettle();
      expect(chip, findsOneWidget);
      expect(find.descendant(of: chip, matching: find.text(tr.assignedToMe)), findsOneWidget);
      expect(find.descendant(of: chip, matching: find.byType(Icon)), findsWidgets);
      for (final id in ['a', 'm1', 'n', 'm2']) {
        expect(find.byKey(Key('matrix-card-$id')), findsOneWidget);
      }
      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(assignedToMeOnly.value, isTrue);
      expect(tester.widget<FilterChip>(chip).selected, isTrue);
      expect(find.byKey(const Key('matrix-card-m1')), findsOneWidget);
      expect(find.byKey(const Key('matrix-card-m2')), findsOneWidget);
      expect(find.byKey(const Key('matrix-card-a')), findsNothing);
      expect(find.byKey(const Key('matrix-card-n')), findsNothing);
      // The count is the filtered one.
      final planBox = find.byKey(const Key('box-plan'));
      expect(find.descendant(of: planBox, matching: find.text('2')), findsOneWidget);

      // Drag and drop place the card among all of the box's tasks: m2 dropped
      // on m1's upper half goes right before m1, after Ayşe's task, not to the top.
      final m1 = find.byKey(const Key('matrix-card-m1'));
      await dragCard(tester, find.byKey(const Key('matrix-card-m2')), tester.getTopLeft(m1) + const Offset(40, 6));
      expect([for (final t in c.tasksIn('work', Quadrant.plan)) t.id], ['a', 'm2', 'm1', 'n']);

      // Another list turns it off.
      await tester.tap(find.byKey(const Key('list-tab-${TaskList.personalId}')));
      await tester.pumpAndSettle();
      expect(assignedToMeOnly.value, isFalse);
      expect(chip, findsNothing);
      await tester.tap(find.byKey(const Key('list-tab-work')));
      await tester.pumpAndSettle();
      expect(tester.widget<FilterChip>(chip).selected, isFalse);
      expect(find.byKey(const Key('matrix-card-a')), findsOneWidget);
      await shutdown(tester);
    },
  );

  testWidgets('Ayarlar: atama bildirimleri anahtarı ayarı değiştirir ve izin istemez', (tester) async {
    await boot(tester);
    await pump(tester, const SettingsPage());
    final tile = find.widgetWithText(SwitchListTile, tr.assignNotificationsSetting);
    await tester.scrollUntilVisible(tile, 200, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(find.text(tr.assignNotificationsHint), findsOneWidget);
    expect(tester.widget<SwitchListTile>(tile).value, isTrue);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(c.settings.assignNotifications, isFalse);
    expect(tester.widget<SwitchListTile>(tile).value, isFalse);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(c.settings.assignNotifications, isTrue);
    expect(scheduler.permissionRequests, 0);
    await shutdown(tester);
  });

  testWidgets(
    'düzenleyici ve Matris: 375 pt ve metin ölçeği 2,0\'da taşma yok; avatarın dokunma alanı gerekmez, çipler ≥ 44 pt',
    (tester) async {
      await boot(tester);
      final t = add('w1', assignee: 'u-ayse');
      await openEditor(tester, t, size: const Size(375, 812), textScale: 2);
      for (final key in ['assignee-none', 'assignee-u-ayse', 'assignee-$me', 'assignee-pending-0']) {
        final chip = find.byKey(Key(key));
        await tester.ensureVisible(chip);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: key);
        expect(tester.getSize(chip).height, greaterThanOrEqualTo(44), reason: key);
        expect(tester.getRect(chip).right, lessThanOrEqualTo(375), reason: key);
      }
      await save(tester);

      c.selectList('work');
      await pump(tester, const MatrixPage(), size: const Size(375, 812), textScale: 2);
      expect(tester.takeException(), isNull);
      final chip = find.byKey(const Key('assigned-to-me'));
      expect(tester.getSize(chip).height, greaterThanOrEqualTo(44));
      expect(tester.getSize(chip).width, greaterThanOrEqualTo(44));
      expect(tester.getRect(chip).right, lessThanOrEqualTo(375));
      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(AssigneeAvatar), findsNothing); // Ayşe's task is filtered out.
      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(find.byType(AssigneeAvatar), findsOneWidget);
      expect(tester.takeException(), isNull);
      await shutdown(tester);
    },
  );
}
