import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:pamnot/features/sharing/share_bridge.dart';
import 'package:pamnot/features/sharing/share_controller.dart';
import 'package:pamnot/features/sharing/share_models.dart';
import 'package:pamnot/features/sync/sync_bridge.dart';
import 'package:pamnot/features/sync/sync_record.dart';
import 'package:pamnot/features/sync/zone_ref.dart';
import 'package:pamnot/models/task.dart';
import 'package:pamnot/models/task_list.dart';

import '../support/fake_share_bridge.dart';
import '../support/sync_harness.dart';

/// A [FakeShareBridge] that writes its calls into the sync bridge's log, so
/// the order of sync and share calls can be checked.
class _OrderedShareBridge extends FakeShareBridge {
  _OrderedShareBridge(this.log);

  final List<String> log;

  /// The next [stop] or [leave] fails like the native side would.
  bool failNext = false;

  @override
  Future<ShareOutcome> present(ZoneRef zone, {required String title, List<GroupMember> invite = const []}) {
    log.add('present');
    return super.present(zone, title: title, invite: invite);
  }

  @override
  Future<List<Participant>?> participants(ZoneRef zone) {
    log.add('participants');
    return super.participants(zone);
  }

  @override
  Future<void> stop(ZoneRef zone) {
    if (failNext) {
      failNext = false;
      throw PlatformException(code: 'failed');
    }
    return super.stop(zone);
  }

  @override
  Future<void> leave(ZoneRef zone) {
    if (failNext) {
      failNext = false;
      throw PlatformException(code: 'failed');
    }
    return super.leave(zone);
  }
}

Participant person(String id, String name, {bool owner = false, bool me = false}) =>
    Participant(id: id, name: name, status: ParticipantStatus.accepted, isOwner: owner, isMe: me);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => initializeDateFormatting());

  final clock = DateTime.utc(2026, 11, 27, 12);
  DateTime now() => clock;
  late Directory files;
  final devices = <Device>[];
  final controllers = <ShareController>[];
  final savedPrint = debugPrint;

  setUp(() {
    files = Directory.systemTemp.createTempSync('pamnot_share');
    Directory('${files.path}/tmp').createSync();
    Directory('${files.path}/cache').createSync();
    mockPathProvider(files);
    debugPrint = (String? m, {int? wrapWidth}) {};
  });

  tearDown(() {
    debugPrint = savedPrint;
    for (final c in controllers) {
      c.dispose();
    }
    controllers.clear();
    for (final d in devices) {
      d.dispose();
    }
    devices.clear();
    clearPathProvider();
    files.deleteSync(recursive: true);
  });

  /// A device whose sync has started (unless [start] is false), with its
  /// loaded share controller (not loaded when [load] is false).
  Future<(Device, ShareController, _OrderedShareBridge)> boot({
    String me = '_me',
    bool start = true,
    bool load = true,
    Map<String, String>? docs,
  }) async {
    final bridge = LoggingSyncBridge()..statusValue = BridgeStatus(account: CloudAccount.available, me: me);
    final d = await Device.boot(clock: now, bridge: bridge);
    devices.add(d);
    d.store.data.addAll(docs ?? const {});
    final share = _OrderedShareBridge(bridge.calls);
    final c = ShareController(app: d.app, sync: d.sync, bridge: share, store: d.store);
    controllers.add(c);
    d.sync.onZonesRemoved = c.zonesRemoved;
    if (load) await c.load();
    if (start) await d.sync.start();
    return (d, c, share);
  }

  SyncRecord sharedList(String owner, TaskList l) => SyncRecord(
    type: RecordType.list,
    id: l.id,
    zone: ZoneRef.shared(owner, 'list-${l.id}'),
    updatedAt: created,
    payload: l.toJson(),
  );

  SyncRecord sharedTask(String owner, String listId, String id) => SyncRecord(
    type: RecordType.task,
    id: id,
    zone: ZoneRef.shared(owner, 'list-$listId'),
    updatedAt: created,
    payload: TaskItem(id: id, title: 'Ortak $id', createdAt: created, listId: listId).toJson(),
  );

  /// Receives the list [id] of [owner] with the tasks [tasks].
  Future<void> receive(Device d, String owner, TaskList list, List<String> tasks, {String token = 'in1'}) async {
    d.bridge.inbox.add(batchOf(token, [sharedList(owner, list), for (final t in tasks) sharedTask(owner, list.id, t)]));
    await d.sync.syncNow();
  }

  const ayse = GroupMember(name: 'Ayşe', email: 'ayse@example.com');
  const ali = GroupMember(name: 'Ali', phone: '+905551112233');

  test('share: önce syncNow, sonra present doğru bölge, başlık ve grubun üyeleriyle; sonra katılımcılar yenilenir', () async {
    final (d, c, share) = await boot();
    final work = d.app.lists.firstWhere((l) => l.id == 'work');
    share.participantsValue = [person('_me', 'Ben', owner: true, me: true), person('_a', 'Ayşe')];
    var notified = 0;
    c.addListener(() => notified++);
    d.bridge.calls.clear();

    expect(c.canShare('work'), isTrue);
    final outcome = await c.share('work', group: const ShareGroup(id: 'g', name: 'Aile', members: [ayse, ali]));

    expect(outcome, ShareOutcome.saved);
    final calls = d.bridge.calls;
    expect(calls.indexOf('syncNow'), greaterThanOrEqualTo(0));
    expect(calls.indexOf('syncNow'), lessThan(calls.indexOf('present')));
    expect(calls.indexOf('present'), lessThan(calls.lastIndexOf('participants')));
    final p = share.presented.single;
    expect(p.zone, const ZoneRef.private('list-work'));
    expect(p.title, work.name);
    expect(p.invite.map((m) => m.name), ['Ayşe', 'Ali']);
    expect(share.asked.last, const ZoneRef.private('list-work'));
    expect(c.isShared('work'), isTrue);
    final info = c.infoFor('work')!;
    expect(info.isOwner, isTrue);
    expect(info.participants.map((x) => x.id), ['_me', '_a']);
    expect(notified, greaterThan(0));
    // Kept for the next launch.
    await pumpEventQueue();
    expect(d.store.data[ShareController.storeKey], contains('_a'));

    // Without a group: no one is invited.
    await c.share('work');
    expect(share.presented.last.invite, isEmpty);
  });

  test('eşitleme kapalıyken share köprüyü çağırmaz ve failed döner', () async {
    final (d, c, share) = await boot(start: false);
    expect(c.canShare('work'), isFalse);
    expect(await c.share('work'), ShareOutcome.failed);
    expect(share.presented, isEmpty);

    await d.sync.start();
    await d.sync.setEnabled(false);
    expect(c.canShare('work'), isFalse);
    expect(await c.share('work'), ShareOutcome.failed);
    expect(share.presented, isEmpty);

    await d.sync.setEnabled(true);
    expect(c.canShare('work'), isTrue);
    // A list that is not here, and a list shared with me, are not shared.
    expect(c.canShare('nope'), isFalse);
    await receive(d, '_abc', const TaskList(id: 'okul', name: 'Okul'), const []);
    expect(c.canShare('shared:_abc:okul'), isFalse);
    expect(await c.share('shared:_abc:okul'), ShareOutcome.failed);
    expect(share.presented, isEmpty);

    // A platform without sharing.
    share.isSupported = false;
    expect(c.canShare('work'), isFalse);
  });

  test('RF2: paylaşılan "shopping" listesi alıcının kendi shopping listesiyle çakışmaz; iki ayrı liste görünür', () async {
    final (d, c, _) = await boot();
    d.addTask('mine', listId: 'shopping');
    final own = d.app.lists.firstWhere((l) => l.id == 'shopping');
    final theirs = TaskList.defaults(tr: true).firstWhere((l) => l.id == 'shopping');
    await receive(d, '_abc', theirs, ['t1']);

    final ids = d.app.lists.map((l) => l.id).toList();
    expect(ids, containsAll(['shopping', 'shared:_abc:shopping']));
    final mine = d.app.lists.firstWhere((l) => l.id == 'shopping');
    expect(mine.builtIn, isTrue);
    expect(mine.order, own.order);
    final shared = d.app.lists.last;
    expect(shared.id, 'shared:_abc:shopping');
    expect(shared.builtIn, isFalse);
    expect(d.app.tasks.firstWhere((t) => t.id == 'mine').listId, 'shopping');
    expect(d.app.tasks.firstWhere((t) => t.id == 't1').listId, 'shared:_abc:shopping');
    expect(c.isShared('shared:_abc:shopping'), isTrue);
    expect(c.isShared('shopping'), isFalse);

    // The owner renames it: it keeps its place here.
    final order = shared.order;
    await receive(d, '_abc', theirs.copyWith(name: 'Market'), const [], token: 'in2');
    final again = d.app.lists.last;
    expect(again.id, 'shared:_abc:shopping');
    expect(again.name, 'Market');
    expect(again.order, order);
    expect(again.builtIn, isFalse);
    await d.settle();
    // Placing it here is not a local edit to send back.
    expect(d.bridge.pushed.where((r) => r.type == RecordType.list && r.zone.isShared), isEmpty);
  });

  test('stopSharing katılımcıda, leave sahipte false döner ve köprü çağrılmaz', () async {
    final (d, c, share) = await boot();
    share.participantsValue = [person('_me', 'Ben', owner: true, me: true), person('_a', 'Ayşe')];
    await c.share('work');
    await receive(d, '_abc', const TaskList(id: 'okul', name: 'Okul'), ['t1']);

    expect(await c.leave('work'), isFalse);
    expect(await c.stopSharing('shared:_abc:okul'), isFalse);
    expect(share.left, isEmpty);
    expect(share.stopped, isEmpty);
    // Not shared at all: nothing to stop.
    expect(await c.stopSharing('home'), isFalse);
    expect(share.stopped, isEmpty);

    // A native failure changes nothing.
    share.failNext = true;
    expect(await c.stopSharing('work'), isFalse);
    expect(c.isShared('work'), isTrue);

    expect(await c.stopSharing('work'), isTrue);
    expect(share.stopped, [const ZoneRef.private('list-work')]);
    expect(c.isShared('work'), isFalse);
    expect(c.infoFor('work'), isNull);
    expect(d.app.lists.map((l) => l.id), contains('work'));
  });

  test('F1: participants başarısızken sahibin girdisi kalır ve stopSharing köprüyü çağırır', () async {
    final (d, c, share) = await boot();
    share.participantsValue = [person('_me', 'Ben', owner: true, me: true), person('_a', 'Ayşe')];
    await c.share('work');
    expect(c.isShared('work'), isTrue);

    share.participantsFail = true;
    await c.refresh('work');
    await c.refresh();
    share.signal('shares');
    await d.settle();
    expect(c.isShared('work'), isTrue);
    expect(c.infoFor('work')!.participants.map((p) => p.id), ['_me', '_a']);
    expect(d.store.data[ShareController.storeKey], contains('"work"'));

    expect(await c.stopSharing('work'), isTrue);
    expect(share.stopped, [const ZoneRef.private('list-work')]);
    expect(c.isShared('work'), isFalse);
  });

  test('F1: tam refresh eşitleme açıkken kendi listelerini de sorar; sahibin ikinci cihazı paylaşımı öğrenir', () async {
    final (d, c, share) = await boot();
    expect(c.isShared('work'), isFalse);
    share.participantsValue = [person('_me', 'Ben', owner: true, me: true), person('_a', 'Ayşe')];
    share.signal('shares');
    await d.settle();
    expect(share.asked, contains(const ZoneRef.private('list-work')));
    expect(c.isShared('work'), isTrue);
    expect(c.infoFor('work')!.isOwner, isTrue);
    expect(share.presented, isEmpty);

    // Not shared any more: an empty answer forgets it.
    share.participantsValue = const [];
    await c.refresh();
    expect(c.isShared('work'), isFalse);
  });

  test('F1: eşitleme kapalıyken tam refresh kendi listelerini sormaz', () async {
    final (_, c, share) = await boot(start: false);
    share.participantsValue = [person('_me', 'Ben', owner: true, me: true), person('_a', 'Ayşe')];
    await c.refresh();
    expect(share.asked, isEmpty);
    expect(c.isShared('work'), isFalse);
  });

  test('leave: liste ve görevleri yerelden kalkar; alıcının diğer listeleri ve görevleri durur', () async {
    final (d, c, share) = await boot();
    d.addTask('mine', listId: 'home');
    await receive(d, '_abc', const TaskList(id: 'okul', name: 'Okul'), ['t1', 't2']);
    await receive(d, '_xyz', const TaskList(id: 'spor', name: 'Spor'), ['t3'], token: 'in2');
    share.participantsValue = [person('_abc', 'Sahip', owner: true), person('_me', 'Ben', me: true)];
    await c.refresh('shared:_abc:okul');
    await d.settle();
    d.bridge.pushed.clear();
    final listsBefore = d.app.lists.length;

    share.failNext = true;
    expect(await c.leave('shared:_abc:okul'), isFalse);
    expect(d.app.lists.map((l) => l.id), contains('shared:_abc:okul'));

    expect(await c.leave('shared:_abc:okul'), isTrue);
    expect(share.left, [const ZoneRef.shared('_abc', 'list-okul')]);
    expect(d.app.lists.map((l) => l.id), isNot(contains('shared:_abc:okul')));
    expect(d.app.lists.length, listsBefore - 1);
    expect(d.app.tasks.map((t) => t.id), unorderedEquals(['mine', 't3']));
    expect(d.app.tasks.firstWhere((t) => t.id == 'mine').listId, 'home');
    expect(c.infoFor('shared:_abc:okul'), isNull);
    expect(c.isShared('shared:_xyz:spor'), isTrue);

    // Leaving deletes nothing in iCloud: no tombstone goes to the owner.
    await d.settle();
    expect(d.bridge.pushed.where((r) => r.zone == const ZoneRef.shared('_abc', 'list-okul')), isEmpty);
    expect(d.bridge.erased, isEmpty);
    expect(d.sync.index['task:t1'], isNull);
    expect(d.sync.index['list:shared:_abc:okul'], isNull);
  });

  test('paylaşım durunca (zonesRemoved) liste katılımcıdan kalkar; sahibin cihazında liste ve görevleri aynen kalır', () async {
    // The owner.
    final (owner, oc, os) = await boot(me: '_own');
    owner.addTask('w1', listId: 'work');
    os.participantsValue = [person('_own', 'Sahip', owner: true, me: true), person('_me', 'Ben')];
    await oc.share('work');
    await owner.settle();
    final ownerTasks = owner.app.tasks.toList();
    final ownerLists = owner.app.lists.toList();

    // The participant.
    final (d, c, share) = await boot();
    await receive(d, '_own', ownerLists.firstWhere((l) => l.id == 'work'), ['w1']);
    share.participantsValue = os.participantsValue;
    await c.refresh();
    expect(c.isShared('shared:_own:work'), isTrue);
    expect(c.infoFor('shared:_own:work')!.isOwner, isFalse);

    expect(await oc.stopSharing('work'), isTrue);
    d.bridge.inbox.add(const IncomingBatch(token: 'gone', removedZones: ['shared:_own:list-work']));
    await d.sync.syncNow();

    expect(d.app.lists.map((l) => l.id), isNot(contains('shared:_own:work')));
    expect(d.app.tasks.where((t) => t.listId == 'shared:_own:work'), isEmpty);
    expect(c.infoFor('shared:_own:work'), isNull);
    await pumpEventQueue();
    expect(d.store.data[ShareController.storeKey], isNot(contains('shared:_own:work')));

    expect(owner.app.lists.map((l) => l.id), ownerLists.map((l) => l.id));
    expect(owner.app.tasks.map((t) => t.id), ownerTasks.map((t) => t.id));
    expect(owner.app.tasks.single.listId, 'work');
  });

  test('load / açılış / onResume hiçbir zaman bridge.present çağırmaz', () async {
    final stored = jsonEncode({
      'v': 1,
      'lists': {
        'work': [person('_me', 'Ben', owner: true, me: true).toWire(), person('_a', 'Ayşe').toWire()],
      },
    });
    final (d, c, share) = await boot(docs: {ShareController.storeKey: stored});
    expect(c.isShared('work'), isTrue);
    share.participantsValue = [person('_me', 'Ben', owner: true, me: true), person('_a', 'Ayşe')];
    await receive(d, '_abc', const TaskList(id: 'okul', name: 'Okul'), ['t1']);
    await c.load();
    await c.refresh();
    await d.sync.onResume();
    share.signal('shares');
    await d.settle();
    expect(share.presented, isEmpty);
    expect(share.stopped, isEmpty);
    expect(share.left, isEmpty);
    // The stored shares are known again without asking.
    expect(c.isShared('work'), isTrue);
  });

  test('knownPeople önceki paylaşımlardaki kişileri tekrarsız döner; kendimi içermez', () async {
    final (_, c, share) = await boot();
    share.participantsValue = [person('_me', 'Ben', owner: true, me: true), person('_a', 'Ayşe')];
    const me = GroupMember(name: 'Ben', email: 'ben@example.com');
    await c.share('work', group: const ShareGroup(id: 'g1', name: 'Aile', members: [ayse, ali, me]));
    await c.share(
      'home',
      group: const ShareGroup(id: 'g2', name: 'Ev', members: [GroupMember(name: 'Ayşe Y.', email: ' AYSE@example.com '), ali]),
    );
    await c.stopSharing('work');

    final people = c.knownPeople();
    expect(people.map((m) => m.name), ['Ayşe', 'Ali']);

    // Kept across launches.
    final again = ShareController(app: c.app, sync: c.sync, bridge: share, store: c.store);
    controllers.add(again);
    await again.load();
    expect(again.knownPeople().map((m) => m.name), ['Ayşe', 'Ali']);
  });

  test('ownerOf: paylaşılmayan liste → me; shared:_abc:okul → _abc', () async {
    final (d, c, _) = await boot();
    expect(c.me, '_me');
    expect(c.ownerOf('work'), '_me');
    expect(c.ownerOf('shared:_abc:okul'), '_abc');
    // A received list is shared while it is here.
    expect(c.isShared('shared:_abc:okul'), isFalse);
    await receive(d, '_abc', const TaskList(id: 'okul', name: 'Okul'), const []);
    expect(c.isShared('shared:_abc:okul'), isTrue);
    expect(c.infoFor('shared:_abc:okul')!.isOwner, isFalse);
    expect(c.isShared('work'), isFalse);
  });

  test('bozuk shares belgesi boş sayılır; çözülemeyen belge yüklemede bilinmiyor bildirir', () async {
    for (final doc in ['{not json', '[]', '{"v":1,"lists":7}', '{"v":1,"lists":{"work":[{"id":3}]},"people":[1]}']) {
      final (_, c, _) = await boot(start: false, load: false, docs: {ShareController.storeKey: doc});
      // Seventh final fix wave F2: a document that cannot be decoded is
      // reported, so sync counts whether a list is shared as not known.
      final undecodable = doc == '{not json' || doc == '[]';
      if (undecodable) {
        await expectLater(c.load(), throwsFormatException, reason: doc);
      } else {
        await c.load();
      }
      expect(c.isShared('work'), isFalse, reason: doc);
      expect(c.infoFor('work'), isNull, reason: doc);
      expect(c.knownPeople(), isEmpty, reason: doc);
    }
  });
}
