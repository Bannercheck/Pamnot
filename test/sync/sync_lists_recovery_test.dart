import 'package:flutter_test/flutter_test.dart';
import 'package:pamnot/features/sync/remote_batch.dart';
import 'package:pamnot/features/sync/sync_bridge.dart';
import 'package:pamnot/features/sync/sync_controller.dart';
import 'package:pamnot/features/sync/zone_ref.dart';
import 'package:pamnot/models/task_list.dart';
import 'package:pamnot/state/app_controller.dart';

import '../support/sync_harness.dart';
import '../support/sync_records.dart';
import '../support/sync_test_env.dart';

/// Fourth final fix wave F1 and F2: after the lists document could not be
/// read, a recovery mark stays on disk until the lists the sync index knows
/// came back from iCloud. Their placeholders are put in place as soon as
/// sync is loaded, whether or not it can start; while the mark is there no
/// list is ever sent as deleted; the first sync that runs asks iCloud for
/// the placeholders' real records again, and only then is the mark dropped.
void main() {
  final env = SyncTestEnv()..install();

  const broken = '{"items": [{"id": "work", "name": "İş"';
  const key = AppController.listsRecoveryKey;

  /// A device with tasks in 'work' and the custom list 'C1', the shared
  /// list L1 and the private list P1 (no task in it), all in iCloud; then
  /// its lists document breaks.
  Future<Device> brokenDevice() async {
    final d = await env.boot();
    d.app.applyRemote(RemoteBatch(lists: [const TaskList(id: 'C1', name: 'Kitaplar', order: 7)]));
    d.addTask('c1');
    d.addTask('k1', listId: 'C1');
    await d.sync.start();
    d.bridge.inbox.add(batchOf('t1', [sharedList('own1', 'L1'), sharedTask('own1', 'L1', 'st1'), privateList('P1')]));
    await d.sync.syncNow();
    d.bridge.inbox.add(IncomingBatch(token: 't2', sent: d.sync.index.dirtyKeys.toList()));
    await d.sync.syncNow();
    await d.app.flush();
    d.dispose();
    env.devices.remove(d);
    d.store.data['lists'] = broken;
    d.bridge
      ..pushed.clear()
      ..calls.clear()
      ..starts.clear();
    return d;
  }

  Future<void> close(Device d) async {
    await d.settle();
    await d.app.flush();
    d.dispose();
    env.devices.remove(d);
  }

  bool placeholder(Device d, String id) => d.app.lists.any((l) => l.id == id && l.recovered);

  /// The probe: the session with the broken document ends before sync ran
  /// ([session] keeps it from starting); the next launch syncs.
  Future<void> probe(Future<void> Function(Device) session, {void Function(Device)? before}) async {
    final old = await brokenDevice();
    final e = await env.boot(bridge: old.bridge, store: old.store);
    expect(e.store.data[key], isNotNull, reason: 'the mark is written at load');
    before?.call(e);
    await session(e);
    // The placeholders are there although sync did not run.
    expect(placeholder(e, 'P1'), isTrue);
    expect(e.bridge.calls, isNot(contains('refetch')));
    await close(e);
    expect(e.store.data[key], isNotNull, reason: 'nothing came back yet');

    old.bridge.statusValue = const BridgeStatus(account: CloudAccount.available, me: '_me', initialFetchDone: true);
    old.bridge.cloud['list:P1'] = privateList('P1').toWire();
    final f = await env.boot(bridge: old.bridge, store: old.store);
    expect(f.app.unreadableSlices, isEmpty);
    if (!f.app.settings.iCloudSync) f.app.updateSettings(f.app.settings.copyWith(iCloudSync: true));
    await f.sync.start();
    await f.settle();
    // No list was sent as deleted, P1 least of all.
    expect(f.bridge.pushed.where((r) => r.type == RecordType.list && r.deleted), isEmpty);
    expect(f.sync.index['list:P1']!.deleted, isFalse);
    // Its real record came back and replaced the placeholder.
    expect({for (final r in f.bridge.refetched) '${r.type.name}:${r.id}'}, containsAll(['list:P1', 'list:C1', 'list:L1']));
    final p1 = f.app.lists.singleWhere((l) => l.id == 'P1');
    expect((p1.name, p1.recovered), ('Özel', false));
    expect(f.store.data[key], isNull, reason: 'the recovery is done');
  }

  test('sonda: eşitleme kapalıyken kapanan bozuk oturumdan sonra görevsiz özel liste iCloud\'da silinmez', () async {
    await probe((e) async {
      e.app.updateSettings(e.app.settings.copyWith(iCloudSync: false));
      await e.sync.start();
    });
  });

  test('sonda: hesap sorusu beklerken kapanan bozuk oturumdan sonra liste silinmez', () async {
    await probe(
      (e) async {
        await e.sync.start();
        expect(e.sync.accountPrompt, isTrue);
      },
      before: (e) => e.bridge.statusValue = const BridgeStatus(account: CloudAccount.available, me: '_other'),
    );
  });

  test('sonda: hesap yokken kapanan bozuk oturumdan sonra liste silinmez', () async {
    await probe(
      (e) async {
        await e.sync.start();
        expect(e.sync.status.state, SyncState.noAccount);
      },
      before: (e) => e.bridge.statusValue = const BridgeStatus(account: CloudAccount.noAccount),
    );
  });

  test('yer tutucular eşitleme başlamadan, yalnız yükleme ile kurulur (toplantılar okunamasa da)', () async {
    final old = await brokenDevice();
    final e = await env.boot(bridge: old.bridge, store: old.store);
    expect(placeholder(e, 'P1'), isFalse);
    await e.sync.recoverLists();
    expect(placeholder(e, 'P1'), isTrue);
    expect(e.bridge.starts, isEmpty);
  });

  test('işaret varken liste silme işareti üretilmez; yeniden isteme bitince yerel silme gider', () async {
    final old = await brokenDevice();
    final e = await env.boot(bridge: old.bridge, store: old.store);
    e.app.updateSettings(e.app.settings.copyWith(iCloudSync: false));
    await e.sync.start();
    await close(e);

    // Next launch: the refetch fails, so the mark stays and nothing is deleted.
    old.bridge.failNextRefetch = true;
    final f = await env.boot(bridge: old.bridge, store: old.store);
    f.app.updateSettings(f.app.settings.copyWith(iCloudSync: true));
    await f.sync.start();
    f.app.deleteList('C1');
    await f.settle();
    expect(f.bridge.pushed.where((r) => r.type == RecordType.list && r.deleted), isEmpty);
    expect(f.store.data[key], isNotNull);
    expect(f.sync.index['list:P1']!.deleted, isFalse);

    // The next round asks again; once done, the user's deletion goes.
    await f.sync.syncNow();
    await f.settle();
    expect(f.store.data[key], isNull);
    expect(recordKeys(f.bridge.pushed.where((r) => r.deleted)), contains('list:C1'));
    expect(f.bridge.pushed.where((r) => r.deleted && r.id == 'P1'), isEmpty);
  });

  for (final supported in [false, true]) {
    test('eşitleme hiç kullanılmamışsa işaret yer tutucular kurulunca silinir (iCloud ${supported ? 'var' : 'yok'})',
        () async {
      final d = await env.boot(bridge: LoggingSyncBridge(isSupported: supported));
      d.addTask('a1', listId: 'X9');
      await close(d);
      d.store.data['lists'] = broken;
      final e = await env.boot(bridge: d.bridge, store: d.store);
      expect(e.store.data[key], isNotNull);
      await e.sync.recoverLists();
      expect(placeholder(e, 'X9'), isTrue);
      expect(e.store.data[key], isNull);
      expect(e.bridge.calls.where((c) => c != 'onSignal'), isEmpty);
    });
  }
}
