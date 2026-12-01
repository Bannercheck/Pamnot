import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pamnot/data/store.dart';
import 'package:pamnot/features/features.dart';
import 'package:pamnot/features/sharing/assignment.dart';
import 'package:pamnot/features/sharing/groups_store.dart';
import 'package:pamnot/features/sharing/share_bridge.dart';
import 'package:pamnot/features/sharing/share_controller.dart';
import 'package:pamnot/features/sharing/share_models.dart';
import 'package:pamnot/features/sync/zone_ref.dart';
import 'package:pamnot/l10n/strings.dart';
import 'package:pamnot/models/settings.dart';
import 'package:pamnot/models/task.dart';
import 'package:pamnot/state/app_controller.dart';
import 'package:pamnot/theme/pamnot_theme.dart';

import '../support/fake_share_bridge.dart';

Participant p(String id, String name, [ParticipantStatus status = ParticipantStatus.accepted, bool owner = false]) =>
    Participant(id: id, name: name, status: status, isOwner: owner);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Participant', () {
    test('initials: iki ad → iki baş harf; tek ad → ilk harf; boş ad → ?', () {
      expect(p('a', 'Ayşe Yılmaz').initials, 'AY');
      expect(p('a', 'ayşe yılmaz').initials, 'AY');
      expect(p('a', 'irem').initials, 'İ');
      expect(p('a', '  Mehmet Ali Kaya ').initials, 'MK');
      expect(p('a', 'Ali').initials, 'A');
      expect(p('a', '').initials, '?');
      expect(p('a', '   ').initials, '?');
    });

    test('colorIndex: aynı kimlik hep aynı renk, kimlik yoksa ad; pastels içinde', () {
      expect(p('_abc', 'Ayşe').colorIndex, p('_abc', 'Başka ad').colorIndex);
      expect(p('', 'Ayşe').colorIndex, p('', 'Ayşe').colorIndex);
      final ids = [for (var i = 0; i < 40; i++) '_user$i'];
      final colors = {for (final id in ids) p(id, 'x').colorIndex};
      expect(colors.every((c) => c >= 0 && c < pastels.length), isTrue);
      expect(colors.length, greaterThan(1));
    });

    test('ShareInfo.assignable yalnız accepted olanları (sahip dahil) verir', () {
      final info = ShareInfo(
        listId: 'work',
        isOwner: true,
        participants: [
          p('_o', 'Sahip', ParticipantStatus.accepted, true),
          p('_a', 'Ayşe'),
          p('', 'Bekleyen', ParticipantStatus.pending),
          p('_r', 'Çıkan', ParticipantStatus.removed),
        ],
      );
      expect([for (final x in info.assignable) x.id], ['_o', '_a']);
    });
  });

  group('GroupsStore', () {
    test('ekle, yeniden adlandır, üye ekle/çıkar, sil ve kalıcılık', () async {
      final store = MemoryStore();
      final groups = GroupsStore(store);
      await groups.load();
      var notified = 0;
      groups.addListener(() => notified++);

      final family = groups.add('Aile');
      final work = groups.add('İş');
      groups.rename(family.id, 'Ailem');
      groups.addMember(family.id, const GroupMember(name: 'Ayşe', email: 'ayse@example.com'));
      groups.addMember(family.id, const GroupMember(name: 'Ali', phone: '+905551112233'));
      groups.addMember(family.id, const GroupMember(name: 'Hiçbiri'));
      groups.addMember(family.id, const GroupMember(name: 'Boş', email: ' ', phone: ''));
      groups.removeMember(family.id, 0);
      groups.remove(work.id);
      expect(notified, 7);
      expect(groups.groups.single.name, 'Ailem');
      expect([for (final m in groups.groups.single.members) m.name], ['Ali']);
      await pumpEventQueue();

      final again = GroupsStore(store);
      await again.load();
      expect(again.groups.single.id, family.id);
      expect(again.groups.single.name, 'Ailem');
      expect(again.groups.single.members.single.phone, '+905551112233');
      expect(again.groups.single.members.single.email, isNull);
    });

    test('bilinmeyen grup, geçersiz dizin ve boş yeni ad sessizce atlanır', () async {
      final groups = GroupsStore(MemoryStore());
      await groups.load();
      final g = groups.add('  Aile  ');
      expect(g.name, 'Aile');
      groups.rename('yok', 'x');
      groups.rename(g.id, '   ');
      groups.removeMember(g.id, 3);
      groups.addMember('yok', const GroupMember(name: 'A', email: 'a@b.c'));
      expect(groups.groups.single.name, 'Aile');
      expect(groups.groups.single.members, isEmpty);
    });

    test('bozuk belge boş sayılır; bozuk grup ya da üye atlanır', () async {
      final store = MemoryStore({GroupsStore.storeKey: '{not json'});
      final a = GroupsStore(store);
      await a.load();
      expect(a.groups, isEmpty);

      store.data[GroupsStore.storeKey] = jsonEncode({
        'v': 1,
        'items': [
          {
            'id': 'g1',
            'name': 'Aile',
            'members': [
              {'name': 'Ayşe', 'email': 'a@b.c'},
              {'name': 'Hiçbiri'},
              'x',
            ],
          },
          {'name': 'kimliksiz'},
          42,
        ],
      });
      final b = GroupsStore(store);
      await b.load();
      expect(b.groups.single.id, 'g1');
      expect(b.groups.single.members.single.name, 'Ayşe');
    });
  });

  group('ShareBridge', () {
    test('NoShareBridge desteklemez ve hiçbir şey yapmaz', () async {
      final b = NoShareBridge();
      expect(b.isSupported, isFalse);
      expect(await b.present(ZoneRef.forList('work'), title: 'İş'), ShareOutcome.failed);
      expect(await b.participants(ZoneRef.forList('work')), isEmpty);
      await b.stop(ZoneRef.forList('work'));
      await b.leave(ZoneRef.forList('shared:_o:work'));
      expect(await b.pickContact(), isNull);
      b.onSignal = (_) {};
    });

    test('createShareBridge: iOS dışında NoShareBridge', () {
      expect(createShareBridge(), isA<NoShareBridge>());
    });

    group('MethodChannelShareBridge', () {
      const channel = MethodChannel('app.pamnot/share');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      late List<MethodCall> calls;
      Object? Function(MethodCall call) answer = (_) => null;

      final printed = <String?>[];
      final realPrint = debugPrint;

      setUp(() {
        calls = [];
        answer = (_) => null;
        printed.clear();
        debugPrint = (m, {wrapWidth}) => printed.add(m);
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return answer(call);
        });
      });

      tearDown(() {
        debugPrint = realPrint;
        messenger.setMockMethodCallHandler(channel, null);
        channel.setMethodCallHandler(null);
      });

      test('present bölgeyi, başlığı ve davetlileri gönderir; cevabı okur', () async {
        final b = MethodChannelShareBridge();
        answer = (_) => 'saved';
        final outcome = await b.present(
          ZoneRef.forList('work'),
          title: 'İş',
          invite: const [
            GroupMember(name: 'Ayşe', email: 'a@b.c'),
            GroupMember(name: 'Ali', phone: '+905551112233'),
          ],
        );
        expect(outcome, ShareOutcome.saved);
        expect(calls.single.method, 'present');
        expect(calls.single.arguments, {
          'zone': 'list-work',
          'title': 'İş',
          'invite': [
            {'email': 'a@b.c'},
            {'phone': '+905551112233'},
          ],
        });
        answer = (_) => 'garip';
        expect(await b.present(ZoneRef.forList('work'), title: 'İş'), ShareOutcome.failed);
        answer = (_) => throw PlatformException(code: 'failed');
        expect(await b.present(ZoneRef.forList('work'), title: 'İş'), ShareOutcome.failed);
        expect(printed, ['share present failed: failed']);
      });

      test('participants bozuk katılımcı sözlüğünü atlar', () async {
        final b = MethodChannelShareBridge();
        answer = (_) => [
          {'id': '_o', 'name': 'Sahip', 'status': 'accepted', 'isOwner': true, 'isMe': true},
          {'id': '', 'name': 'Bekleyen', 'status': 'pending', 'isOwner': false, 'isMe': false},
          {'id': '_x', 'name': 'Bilinmeyen', 'status': 'invited'},
          {'id': 7, 'name': 'Sayı', 'status': 'accepted'},
          {'id': '_y', 'status': 'accepted'},
          'bozuk',
          null,
        ];
        final list = (await b.participants(ZoneRef.forList('shared:_o:work')))!;
        expect(calls.single.arguments, {'zone': 'shared:_o:list-work'});
        expect([for (final x in list) x.name], ['Sahip', 'Bekleyen']);
        expect(list.first.isOwner && list.first.isMe, isTrue);
        expect(list.last.status, ParticipantStatus.pending);
        answer = (_) => [];
        expect(await b.participants(ZoneRef.forList('work')), isEmpty);
        // A failure is not "not shared": null, so the last known share stays.
        answer = (_) => 'liste değil';
        expect(await b.participants(ZoneRef.forList('work')), isNull);
        answer = (_) => throw PlatformException(code: 'failed');
        expect(await b.participants(ZoneRef.forList('work')), isNull);
      });

      test('stop ve leave bölgeyi gönderir; pickContact kişiyi okur, geçersizse null', () async {
        final b = MethodChannelShareBridge();
        await b.stop(ZoneRef.forList('work'));
        await b.leave(ZoneRef.forList('shared:_o:work'));
        expect([for (final c in calls) c.method], ['stop', 'leave']);
        expect(calls[0].arguments, {'zone': 'list-work'});
        expect(calls[1].arguments, {'zone': 'shared:_o:list-work'});

        answer = (_) => {'name': 'Ayşe', 'email': 'a@b.c'};
        final m = await b.pickContact();
        expect(m?.name, 'Ayşe');
        expect(m?.email, 'a@b.c');
        expect(m?.phone, isNull);
        answer = (_) => {'name': 'Kimse'};
        expect(await b.pickContact(), isNull);
        answer = (_) => null;
        expect(await b.pickContact(), isNull);
        answer = (_) => throw PlatformException(code: 'failed');
        expect(await b.pickContact(), isNull);
      });

      test('yerel taraf yalnız "shares" sinyalini iletir', () async {
        final b = MethodChannelShareBridge();
        final got = <String>[];
        b.onSignal = got.add;
        Future<void> native(Object? args, [String method = 'signal']) => messenger.handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
          (_) {},
        );
        await native('shares');
        await native('inbox');
        await native(3);
        await native('shares', 'other');
        expect(got, ['shares']);
      });
    });

    test('FakeShareBridge kaydeder ve ayarlanan cevapları verir', () async {
      final b = FakeShareBridge()
        ..outcome = ShareOutcome.cancelled
        ..participantsValue = [p('_a', 'Ayşe')]
        ..contact = const GroupMember(name: 'Ali', phone: '+905551112233');
      final got = <String>[];
      b.onSignal = got.add;
      expect(await b.present(ZoneRef.forList('work'), title: 'İş'), ShareOutcome.cancelled);
      expect(b.presented.single.zone, ZoneRef.forList('work'));
      expect((await b.participants(ZoneRef.forList('work')))!.single.name, 'Ayşe');
      await b.stop(ZoneRef.forList('work'));
      await b.leave(ZoneRef.forList('shared:_o:work'));
      expect(b.stopped.single, ZoneRef.forList('work'));
      expect(b.left.single, ZoneRef.forList('shared:_o:work'));
      expect((await b.pickContact())?.name, 'Ali');
      b.signal('shares');
      expect(got, ['shares']);
    });
  });

  group('ayar, iskeletler ve metinler', () {
    test('assignNotifications varsayılan açık; JSON\'da gidip gelir', () {
      expect(const AppSettings().assignNotifications, isTrue);
      expect(AppSettings.fromJson(const {}).assignNotifications, isTrue);
      final off = const AppSettings().copyWith(assignNotifications: false);
      expect(off.toJson()['assignNotifications'], isFalse);
      expect(AppSettings.fromJson(off.toJson()).assignNotifications, isFalse);
    });

    test('iskeletler LocalTaskPolicy gibi davranır', () async {
      final policy = SharedTaskPolicy();
      final t = TaskItem(id: 't', title: 'x', createdAt: DateTime(2026), listId: 'shared:_o:work', assigneeId: '_b');
      expect(policy.me, '');
      expect(policy.alertsHere(t), isTrue);
      expect(assignmentNotes(before: [t], after: [t], me: '_me'), isEmpty);
      // Task 28 filled in assignedToMe: an open task assigned to '_b'.
      expect(assignedToMe([t], '_b'), [t]);

      final app = AppController(store: MemoryStore(), policy: policy);
      final f = Features(app: app, shareBridge: FakeShareBridge());
      policy.directory = f.shares;
      await f.load();
      expect(f.shares, isA<ShareController>());
      expect(f.groups.groups, isEmpty);
      expect(f.shares.isShared('work'), isFalse);
      expect(f.shares.infoFor('work'), isNull);
      expect(f.shares.canShare('work'), isFalse);
      expect(f.shares.knownPeople(), isEmpty);
      expect(policy.alertsHere(t), isTrue);
      expect(Features.local(app).shareBridge, isA<NoShareBridge>());
    });

    test('K5 metinleri TR ve EN', () {
      const tr = S.tr, en = S.en;
      expect([tr.share, en.share], ['Paylaş', 'Share']);
      expect([tr.shareList, en.shareList], ['Listeyi paylaş', 'Share list']);
      expect([tr.sharedWithMe, en.sharedWithMe], ['Benimle paylaşılan', 'Shared with me']);
      expect([tr.sharedList, en.sharedList], ['Paylaşılan liste', 'Shared list']);
      expect([tr.sharePeople, en.sharePeople], ['Kişiler', 'People']);
      expect([tr.shareOwner, en.shareOwner], ['Sahibi', 'Owner']);
      expect([tr.sharePending, en.sharePending], ['Daveti bekliyor', 'Invitation pending']);
      expect([tr.shareStop, en.shareStop], ['Paylaşımı durdur', 'Stop sharing']);
      expect(
        [tr.shareStopConfirm, en.shareStopConfirm],
        [
          'Liste diğer kişilerin cihazlarından kalkar; sende aynen kalır.',
          "The list is removed from the other people's devices; it stays on yours.",
        ],
      );
      expect([tr.shareLeave, en.shareLeave], ['Listeden ayrıl', 'Leave list']);
      expect(
        [tr.shareLeaveConfirm, en.shareLeaveConfirm],
        [
          'Liste bu cihazdan kalkar; diğer kişilerde kalır.',
          'The list is removed from this device; it stays for the others.',
        ],
      );
      expect(
        [tr.shareNeedsICloud, en.shareNeedsICloud],
        ['Paylaşmak için iCloud eşitlemesi açık olmalı.', 'iCloud sync must be on to share.'],
      );
      expect([tr.shareFailed, en.shareFailed], ['Paylaşım açılamadı.', 'Sharing could not be opened.']);
      expect(
        [tr.shareOnlyOwner, en.shareOnlyOwner],
        ['Bunu yalnız listenin sahibi yapabilir.', 'Only the list owner can do this.'],
      );
      expect([tr.sharePickGroup, en.sharePickGroup], ['Grup seç', 'Choose a group']);
      expect([tr.sharePickPerson, en.sharePickPerson], ['Kişi seç…', 'Choose people…']);
      expect([tr.shareNoGroup, en.shareNoGroup], ['Grup olmadan paylaş', 'Share without a group']);
      expect([tr.groups, en.groups], ['Gruplar', 'Groups']);
      expect([tr.groupNew, en.groupNew], ['Yeni grup', 'New group']);
      expect([tr.groupName, en.groupName], ['Grup adı', 'Group name']);
      expect([tr.groupAddMember, en.groupAddMember], ['Kişi ekle', 'Add person']);
      expect([tr.groupFromContacts, en.groupFromContacts], ['Rehberden seç', 'Choose from Contacts']);
      expect([tr.groupFromShared, en.groupFromShared], ['Daha önce paylaştıkların', 'People you shared with']);
      expect(
        [tr.groupEmpty, en.groupEmpty],
        [
          'Henüz grup yok. "Aile" gibi bir grup oluşturup listeleri tek dokunuşla paylaşabilirsin.',
          'No groups yet. Create one like "Family" to share lists in one tap.',
        ],
      );
      expect([tr.groupDelete, en.groupDelete], ['Grubu sil', 'Delete group']);
      expect([tr.groupMembers(3), en.groupMembers(3)], ['3 kişi', '3 people']);
      expect([tr.assignee, en.assignee], ['Atanan kişi', 'Assignee']);
      expect([tr.assigneeNone, en.assigneeNone], ['Kimse', 'No one']);
      expect([tr.assignedTo('Ayşe'), en.assignedTo('Ayşe')], ['Atanan: Ayşe', 'Assigned to: Ayşe']);
      expect([tr.assignedToMe, en.assignedToMe], ['Bana atananlar', 'Assigned to me']);
      expect(
        [tr.assignedNotice('Süt al'), en.assignedNotice('Süt al')],
        ['Size bir görev atandı: Süt al', 'A task was assigned to you: Süt al'],
      );
      expect(
        [tr.assignedDoneNotice('Süt al'), en.assignedDoneNotice('Süt al')],
        ['Atadığınız görev tamamlandı: Süt al', 'A task you assigned was completed: Süt al'],
      );
      expect(
        [tr.assignNotificationsSetting, en.assignNotificationsSetting],
        ['Atama bildirimleri', 'Assignment notifications'],
      );
      expect(
        [tr.assignNotificationsHint, en.assignNotificationsHint],
        [
          'Sana görev atanınca ve atadığın görev tamamlanınca haber verir.',
          'Tells you when a task is assigned to you and when one you assigned is completed.',
        ],
      );
    });
  });
}
