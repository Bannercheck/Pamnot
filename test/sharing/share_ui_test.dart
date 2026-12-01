import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:pamnot/data/store.dart';
import 'package:pamnot/features/features.dart';
import 'package:pamnot/features/sharing/groups_page.dart';
import 'package:pamnot/features/sharing/share_bridge.dart';
import 'package:pamnot/features/sharing/share_controller.dart';
import 'package:pamnot/features/sharing/share_models.dart';
import 'package:pamnot/features/sync/remote_batch.dart';
import 'package:pamnot/features/sync/sync_settings_page.dart';
import 'package:pamnot/features/sync/zone_ref.dart';
import 'package:pamnot/models/settings.dart';
import 'package:pamnot/models/task_list.dart';
import 'package:pamnot/services/reminder_scheduler.dart';
import 'package:pamnot/state/app_controller.dart';
import 'package:pamnot/state/app_scope.dart';
import 'package:pamnot/theme/pamnot_theme.dart';
import 'package:pamnot/ui/matrix/matrix_page.dart';

import '../support/contrast.dart';
import '../support/fake_share_bridge.dart';
import '../support/fake_sync_bridge.dart';

const _receivedId = 'shared:_ayse:market';

/// A share controller the test drives: sync on or off, the sharing of each
/// list, and a record of every share action.
class _SpyShares extends ShareController {
  _SpyShares({required super.app, required super.sync, required super.bridge, required super.store});

  bool syncOn = true;
  bool fail = false;
  final Map<String, ShareInfo> infos = {};
  final List<(String, ShareGroup?)> shared = [];
  final List<String> stops = [], leaves = [];
  List<GroupMember> known = const [];

  @override
  bool canShare(String listId) => syncOn && !ZoneRef.isSharedListId(listId);

  @override
  bool isShared(String listId) => infos.containsKey(listId);

  @override
  ShareInfo? infoFor(String listId) => infos[listId];

  @override
  Future<ShareOutcome> share(String listId, {ShareGroup? group}) async {
    shared.add((listId, group));
    return fail ? ShareOutcome.failed : ShareOutcome.saved;
  }

  @override
  Future<bool> stopSharing(String listId) async {
    stops.add(listId);
    if (fail) return false;
    infos.remove(listId);
    notifyListeners();
    return true;
  }

  @override
  Future<bool> leave(String listId) async {
    leaves.add(listId);
    if (fail) return false;
    infos.remove(listId);
    app.applyRemote(RemoteBatch(removedLists: {listId}));
    notifyListeners();
    return true;
  }

  @override
  List<GroupMember> knownPeople() => known;
}

class _SpyFeatures extends Features {
  _SpyFeatures(AppController app, FakeShareBridge bridge)
      : super(app: app, shareBridge: bridge, syncBridge: FakeSyncBridge());

  late final _SpyShares spy = _SpyShares(app: app, sync: sync, bridge: shareBridge, store: app.store);

  @override
  ShareController get shares => spy;
}

Participant _p(String id, String name, ParticipantStatus status, {bool owner = false, bool me = false}) =>
    Participant(id: id, name: name, status: status, isOwner: owner, isMe: me);

void main() {
  setUpAll(() => initializeDateFormatting());
  final now = DateTime(2026, 11, 27, 9);

  Future<AppController> newApp(WidgetTester tester, {bool iCloudSync = true}) async {
    final settings = AppSettings(language: AppLanguage.tr, seeded: true, iCloudSync: iCloudSync);
    final c = AppController(
      store: MemoryStore({'settings': jsonEncode(settings.toJson())}),
      scheduler: NoopScheduler(),
      clock: () => now,
      saveDelay: Duration.zero,
    );
    await tester.runAsync(c.load);
    c.applyRemote(const RemoteBatch(lists: [TaskList(id: _receivedId, name: 'Market', order: 9)]));
    return c;
  }

  Future<void> pump(
    WidgetTester tester,
    Features f,
    Widget home, {
    Size size = const Size(390, 844),
    double textScale = 1,
    ThemeMode theme = ThemeMode.light,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(AppScope(
      controller: f.app,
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
    ));
    await tester.pumpAndSettle();
  }

  Future<void> shutdown(WidgetTester tester, Features f) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    f.shares.dispose();
    f.groups.dispose();
    f.sync.dispose();
    f.app.dispose();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Finder tab(String id) => find.byKey(Key('list-tab-$id'));

  Future<void> openEditor(WidgetTester tester, String id) async {
    await tester.ensureVisible(tab(id));
    await tester.pumpAndSettle();
    await tester.longPress(tab(id));
    await tester.pumpAndSettle();
  }

  ShareInfo ownerInfo() => ShareInfo(listId: 'work', isOwner: true, participants: [
        _p('_me', 'Ben Sahip', ParticipantStatus.accepted, owner: true, me: true),
        _p('_ali', 'Ali Kaya', ParticipantStatus.accepted),
        _p('', 'Veli Bekler', ParticipantStatus.pending),
      ]);

  ShareInfo receivedInfo() => ShareInfo(listId: _receivedId, isOwner: false, participants: [
        _p('_ayse', 'Ayşe Yılmaz', ParticipantStatus.accepted, owner: true),
        _p('_me', 'Ben', ParticipantStatus.accepted, me: true),
      ]);

  /// Contrast of [text]'s colour against the open bottom sheet.
  double sheetContrast(WidgetTester tester, Finder text) {
    final color = tester.widget<Text>(text).style!.color!;
    final ctx = tester.element(text);
    final bg = Theme.of(ctx).bottomSheetTheme.backgroundColor!;
    return contrast(color, bg);
  }

  testWidgets('liste düzenleyicisinde ve sekme menüsünde Paylaş var; dokununca grup seçimi açılır', (tester) async {
    final app = await newApp(tester);
    final f = _SpyFeatures(app, FakeShareBridge());
    f.groups.add('Aile');
    await pump(tester, f, const MatrixPage());

    await openEditor(tester, 'work');
    expect(find.byKey(const Key('list-share')), findsOneWidget);
    await tap(tester, find.byKey(const Key('list-share')));
    expect(find.text('Grup seç'), findsOneWidget);
    expect(find.text('Aile'), findsOneWidget);
    expect(find.text('0 kişi'), findsOneWidget);
    expect(find.text('Grup olmadan paylaş'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(f.spy.shared, isEmpty);

    app.selectList('work');
    await tester.pumpAndSettle();
    await tap(tester, find.byKey(const Key('matrix-more')));
    expect(find.text('Paylaş'), findsOneWidget);
    await tap(tester, find.text('Paylaş'));
    expect(find.text('Grup seç'), findsOneWidget);
    await shutdown(tester, f);
  });

  testWidgets('grup seçilince share o grubun üyeleriyle çağrılır; "Grup olmadan paylaş" üyesiz çağırır', (tester) async {
    final app = await newApp(tester);
    final f = _SpyFeatures(app, FakeShareBridge());
    final g = f.groups.add('Aile');
    f.groups.addMember(g.id, const GroupMember(name: 'Ali', email: 'ali@example.com'));
    await pump(tester, f, const MatrixPage());

    await openEditor(tester, 'work');
    await tap(tester, find.byKey(const Key('list-share')));
    expect(find.text('1 kişi'), findsOneWidget);
    await tap(tester, find.text('Aile'));
    expect(f.spy.shared, hasLength(1));
    expect(f.spy.shared.single.$1, 'work');
    expect(f.spy.shared.single.$2!.members.single.email, 'ali@example.com');

    await tap(tester, find.byKey(const Key('list-share')));
    await tap(tester, find.text('Grup olmadan paylaş'));
    expect(f.spy.shared, hasLength(2));
    expect(f.spy.shared.last, ('work', null));
    await shutdown(tester, f);
  });

  testWidgets('eşitleme kapalıyken Paylaş açıklama gösterir ve köprü çağrılmaz', (tester) async {
    final app = await newApp(tester, iCloudSync: false);
    final bridge = FakeShareBridge();
    final f = Features(app: app, shareBridge: bridge);
    await pump(tester, f, const MatrixPage());

    await openEditor(tester, 'work');
    expect(find.byKey(const Key('list-share')), findsOneWidget);
    await tap(tester, find.byKey(const Key('list-share')));
    // The message sits above the editor sheet, where a tap can reach it.
    expect(find.text('Paylaşmak için iCloud eşitlemesi açık olmalı.').hitTestable(), findsOneWidget);
    expect(find.text('Grup seç'), findsNothing);
    await tap(tester, find.widgetWithText(TextButton, 'Tamam'));
    expect(find.text('Paylaşmak için iCloud eşitlemesi açık olmalı.'), findsNothing);
    expect(find.byKey(const Key('list-share')).hitTestable(), findsOneWidget);
    expect(bridge.presented, isEmpty);
    expect(bridge.asked, isEmpty);
    await shutdown(tester, f);
  });

  testWidgets('düzenleyicide paylaş, durdur ve ayrıl hataları sayfanın üstünde görünür', (tester) async {
    final app = await newApp(tester);
    final f = _SpyFeatures(app, FakeShareBridge());
    f.spy.fail = true;
    await pump(tester, f, const MatrixPage());
    final failed = find.text('Paylaşım açılamadı.');

    // Share fails.
    await openEditor(tester, 'work');
    await tap(tester, find.byKey(const Key('list-share')));
    await tap(tester, find.text('Grup olmadan paylaş'));
    expect(f.spy.shared, hasLength(1));
    expect(failed.hitTestable(), findsOneWidget);
    await tap(tester, find.widgetWithText(TextButton, 'Tamam'));
    expect(failed, findsNothing);

    // Stop sharing fails; the editor stays open.
    f.spy.infos['work'] = ownerInfo();
    f.spy.notifyListeners();
    await tester.pumpAndSettle();
    await tap(tester, find.byKey(const Key('share-stop')));
    await tap(tester,
        find.descendant(of: find.byType(AlertDialog), matching: find.widgetWithText(TextButton, 'Paylaşımı durdur')));
    expect(f.spy.stops, ['work']);
    expect(failed.hitTestable(), findsOneWidget);
    await tap(tester, find.widgetWithText(TextButton, 'Tamam'));
    expect(find.byKey(const Key('share-stop')).hitTestable(), findsOneWidget);
    Navigator.of(tester.element(find.byKey(const Key('share-stop')))).pop();
    await tester.pumpAndSettle();

    // Leave fails; the list stays.
    f.spy.infos[_receivedId] = receivedInfo();
    f.spy.notifyListeners();
    await tester.pumpAndSettle();
    await openEditor(tester, _receivedId);
    await tap(tester, find.byKey(const Key('list-leave')));
    await tap(tester,
        find.descendant(of: find.byType(AlertDialog), matching: find.widgetWithText(TextButton, 'Listeden ayrıl')));
    expect(f.spy.leaves, [_receivedId]);
    expect(failed.hitTestable(), findsOneWidget);
    await tap(tester, find.widgetWithText(TextButton, 'Tamam'));
    expect(app.lists.any((l) => l.id == _receivedId), isTrue);
    await shutdown(tester, f);
  });

  testWidgets('paylaşılan listenin çipinde kişi simgesi ve erişilebilir etiket var', (tester) async {
    final handle = tester.ensureSemantics();
    final app = await newApp(tester);
    final f = _SpyFeatures(app, FakeShareBridge());
    f.spy.infos['work'] = ownerInfo();
    f.spy.infos[_receivedId] = receivedInfo();
    await pump(tester, f, const MatrixPage());

    Finder people(String id) => find.descendant(of: tab(id), matching: find.byIcon(Icons.group_outlined));
    expect(people('work'), findsOneWidget);
    expect(people(_receivedId), findsOneWidget);
    expect(people('personal'), findsNothing);
    // Read after the list's name: "İş, Paylaşılan liste".
    expect(tester.getSemantics(tab('work')).value, 'Paylaşılan liste');
    expect(tester.getSemantics(tab(_receivedId)).value, 'Benimle paylaşılan');
    expect(tester.getSemantics(tab('personal')).value, isEmpty);
    handle.dispose();
    await shutdown(tester, f);
  });

  testWidgets('Kişiler: bekleyen davetli soluk ve "Daveti bekliyor" etiketli; kontrast ≥ 4,5:1', (tester) async {
    for (final theme in [ThemeMode.light, ThemeMode.dark]) {
      final app = await newApp(tester);
      final f = _SpyFeatures(app, FakeShareBridge());
      f.spy.infos['work'] = ownerInfo();
      await pump(tester, f, const MatrixPage(), theme: theme);
      await openEditor(tester, 'work');

      expect(find.text('Kişiler'), findsOneWidget);
      expect(find.text('Sahibi'), findsOneWidget);
      expect(find.text('Daveti bekliyor'), findsOneWidget);
      final owner = find.text('Ben Sahip'), accepted = find.text('Ali Kaya'), pending = find.text('Veli Bekler');
      for (final name in [owner, accepted, pending]) {
        await tester.ensureVisible(name);
        expect(name, findsOneWidget);
      }
      // Faded: a weaker colour than an accepted person, but still readable.
      final pendingColor = tester.widget<Text>(pending).style!.color!;
      expect(pendingColor, isNot(tester.widget<Text>(accepted).style!.color!));
      expect(sheetContrast(tester, pending), greaterThanOrEqualTo(4.5), reason: '$theme');
      expect(sheetContrast(tester, find.text('Daveti bekliyor')), greaterThanOrEqualTo(4.5), reason: '$theme');
      expect(sheetContrast(tester, accepted), greaterThanOrEqualTo(4.5), reason: '$theme');

      // Tapping Share again on a shared list goes straight to the system
      // screen, which manages the people.
      await tap(tester, find.byKey(const Key('list-share')));
      expect(find.text('Grup seç'), findsNothing);
      expect(f.spy.shared, [('work', null)]);
      await shutdown(tester, f);
    }
  });

  testWidgets('sahipte "Paylaşımı durdur" onayla çalışır; katılımcıda "Listeyi sil" yok, "Listeden ayrıl" var',
      (tester) async {
    final app = await newApp(tester);
    final f = _SpyFeatures(app, FakeShareBridge());
    f.spy.infos['work'] = ownerInfo();
    f.spy.infos[_receivedId] = receivedInfo();
    await pump(tester, f, const MatrixPage());

    // Owner: Stop sharing, after a full-sentence confirmation.
    await openEditor(tester, 'work');
    expect(find.byKey(const Key('list-delete')), findsOneWidget);
    expect(find.byKey(const Key('list-leave')), findsNothing);
    await tap(tester, find.byKey(const Key('share-stop')));
    expect(find.text('Liste diğer kişilerin cihazlarından kalkar; sende aynen kalır.'), findsOneWidget);
    await tap(tester, find.widgetWithText(TextButton, 'Vazgeç'));
    expect(f.spy.stops, isEmpty);
    await tap(tester, find.byKey(const Key('share-stop')));
    await tap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.widgetWithText(TextButton, 'Paylaşımı durdur')));
    expect(f.spy.stops, ['work']);
    expect(find.text('Kişiler'), findsNothing);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    // Participant: no Delete, no Share; Leave after a confirmation.
    await openEditor(tester, _receivedId);
    expect(find.text('Listeyi sil'), findsNothing);
    expect(find.byKey(const Key('list-delete')), findsNothing);
    expect(find.byKey(const Key('list-share')), findsNothing);
    expect(find.byKey(const Key('share-stop')), findsNothing);
    expect(find.text('Ayşe Yılmaz'), findsOneWidget);
    await tap(tester, find.byKey(const Key('list-leave')));
    expect(find.text('Liste bu cihazdan kalkar; diğer kişilerde kalır.'), findsOneWidget);
    await tap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.widgetWithText(TextButton, 'Listeden ayrıl')));
    expect(f.spy.leaves, [_receivedId]);
    expect(app.lists.any((l) => l.id == _receivedId), isFalse);
    expect(find.text('Listeden ayrıl'), findsNothing);
    await shutdown(tester, f);
  });

  testWidgets('Gruplar: grup oluştur, rehberden üye ekle, sil ve Geri al', (tester) async {
    final app = await newApp(tester);
    final bridge = FakeShareBridge()..contact = const GroupMember(name: 'Ayşe Yılmaz', email: 'ayse@example.com');
    final f = _SpyFeatures(app, bridge);
    f.spy.known = const [GroupMember(name: 'Can Demir', phone: '+905551112233')];
    await pump(tester, f, const SyncSettingsPage());

    await tap(tester, find.text('Gruplar'));
    expect(find.byType(GroupsPage), findsOneWidget);
    expect(find.textContaining('Henüz grup yok'), findsOneWidget);

    await tap(tester, find.byKey(const Key('group-new')));
    await tester.enterText(find.byType(TextField), '  Aile ');
    await tester.pump();
    await tap(tester, find.widgetWithText(FilledButton, 'Kaydet'));
    expect(f.groups.groups.single.name, 'Aile');
    expect(find.text('Aile'), findsOneWidget);
    expect(find.text('0 kişi'), findsOneWidget);

    final id = f.groups.groups.single.id;
    await tap(tester, find.byKey(Key('group-add-$id')));
    expect(find.text('Rehberden seç'), findsOneWidget);
    expect(find.text('Daha önce paylaştıkların'), findsOneWidget);
    await tap(tester, find.text('Rehberden seç'));
    expect(f.groups.groups.single.members.single.email, 'ayse@example.com');
    expect(find.text('Ayşe Yılmaz'), findsOneWidget);

    await tap(tester, find.byKey(Key('group-add-$id')));
    await tap(tester, find.text('Can Demir'));
    expect(f.groups.groups.single.members.map((m) => m.name), ['Ayşe Yılmaz', 'Can Demir']);
    expect(find.text('2 kişi'), findsOneWidget);

    // Rename.
    await tap(tester, find.byKey(Key('group-menu-$id')));
    await tap(tester, find.text('Düzenle'));
    await tester.enterText(find.byType(TextField), 'Ev');
    await tester.pump();
    await tap(tester, find.widgetWithText(FilledButton, 'Kaydet'));
    expect(f.groups.groups.single.name, 'Ev');

    // Delete, then Undo brings the group back with its people.
    await tap(tester, find.byKey(Key('group-menu-$id')));
    await tap(tester, find.text('Grubu sil'));
    expect(f.groups.groups, isEmpty);
    expect(find.text('Geri al'), findsOneWidget);
    await tap(tester, find.text('Geri al'));
    expect(f.groups.groups.single.name, 'Ev');
    expect(f.groups.groups.single.members.map((m) => m.name), ['Ayşe Yılmaz', 'Can Demir']);
    await shutdown(tester, f);
  });

  testWidgets('paylaşım ve grup ekranları: 375 pt ve metin ölçeği 2,0\'da taşma yok; denetimler ≥ 44 pt ve etiketli',
      (tester) async {
    final handle = tester.ensureSemantics();
    const small = Size(375, 812);
    final app = await newApp(tester);
    final f = _SpyFeatures(app, FakeShareBridge());
    final g = f.groups.add('Çok uzun adlı bir aile grubu');
    f.groups.addMember(g.id, const GroupMember(name: 'Ayşe Yılmaz Uzunsoyadlıoğlu', email: 'ayse.uzun@example.com'));
    f.spy.infos['work'] = ownerInfo();
    f.spy.infos[_receivedId] = receivedInfo();

    Future<void> checkTargets() async {
      await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    }

    // Owner's editor with people and the group picker.
    await pump(tester, f, const MatrixPage(), size: small, textScale: 2);
    await openEditor(tester, 'work');
    expect(tester.takeException(), isNull);
    await checkTargets();
    await tap(tester, find.byKey(const Key('share-stop')));
    expect(tester.takeException(), isNull);
    await tap(tester, find.widgetWithText(TextButton, 'Vazgeç'));
    f.spy.infos.remove('work');
    await tap(tester, find.byKey(const Key('list-share')));
    expect(find.text('Grup seç'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await checkTargets();
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();

    // Participant's editor.
    await pump(tester, f, const MatrixPage(), size: small, textScale: 2);
    await openEditor(tester, _receivedId);
    expect(tester.takeException(), isNull);
    await checkTargets();
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();

    // Groups page and its add-person sheet.
    await pump(tester, f, const GroupsPage(), size: small, textScale: 2);
    expect(tester.takeException(), isNull);
    await checkTargets();
    await tap(tester, find.byKey(Key('group-add-${g.id}')));
    expect(tester.takeException(), isNull);
    await checkTargets();
    handle.dispose();
    await shutdown(tester, f);
  });
}

