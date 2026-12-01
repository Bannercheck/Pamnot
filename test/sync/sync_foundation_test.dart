import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pamnot/data/store.dart';
import 'package:pamnot/features/features.dart';
import 'package:pamnot/features/meetings/meeting.dart';
import 'package:pamnot/features/sync/conflict_log.dart';
import 'package:pamnot/features/sync/snapshot.dart';
import 'package:pamnot/features/sync/sync_bridge.dart';
import 'package:pamnot/features/sync/sync_controller.dart';
import 'package:pamnot/features/sync/sync_record.dart';
import 'package:pamnot/features/sync/zone_ref.dart';
import 'package:pamnot/l10n/strings.dart';
import 'package:pamnot/models/settings.dart';
import 'package:pamnot/state/app_controller.dart';

import '../support/fake_sync_bridge.dart';

/// v3 milestone K4 foundation: the record envelope, the bridge contract,
/// the meeting snapshot, the `iCloudSync` setting and the K4 strings.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('app.pamnot/sync');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  final updated = DateTime.utc(2026, 11, 27, 14, 5, 30, 250);

  group('SyncRecord', () {
    test('toWire: payload JSON dizgisi, updatedAt ms UTC, bölge dizgisi; asset yalnız varsa', () {
      final r = SyncRecord(
        type: RecordType.task,
        id: 'a1',
        zone: const ZoneRef.shared('_owner1', 'list-work'),
        updatedAt: updated,
        payload: const {'title': 'Rapor', 'done': false},
      );
      expect(r.key, 'task:a1');
      final w = r.toWire();
      expect(w, {
        'type': 'task',
        'id': 'a1',
        'zone': 'shared:_owner1:list-work',
        'updatedAt': updated.millisecondsSinceEpoch,
        'deleted': false,
        'payload': '{"title":"Rapor","done":false}',
      });
      expect(w.containsKey('asset'), isFalse);
      expect(jsonDecode(w['payload']! as String), {'title': 'Rapor', 'done': false});

      final local = DateTime(2026, 11, 27, 17, 5, 30, 250);
      final note = SyncRecord(
        type: RecordType.note,
        id: 'n1',
        zone: ZoneRef.personal,
        updatedAt: local,
        deleted: true,
        assetPath: '/tmp/ink-n1',
      ).toWire();
      expect(note['updatedAt'], local.toUtc().millisecondsSinceEpoch);
      expect(note['zone'], 'personal');
      expect(note['deleted'], isTrue);
      expect(note['payload'], '{}');
      expect(note['asset'], '/tmp/ink-n1');
    });
  });

  group('NoSyncBridge', () {
    test('desteklenmiyor; take boş; hiçbir kanal çağrısı yapmaz', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (c) async {
        calls.add(c);
        return null;
      });
      final b = NoSyncBridge();
      expect(b.isSupported, isFalse);
      final batch = await b.take();
      expect(batch.isEmpty, isTrue);
      expect(batch.token, '');
      final st = await b.start(enabled: true);
      expect(st.account, CloudAccount.unknown);
      await b.push([SyncRecord(type: RecordType.habit, id: 'h', zone: ZoneRef.personal, updatedAt: updated)]);
      await b.ack('x');
      await b.syncNow();
      await b.reset();
      b.onSignal = (_) {};
      expect(calls, isEmpty);
    });

    test('createSyncBridge: iOS dışında NoSyncBridge', () {
      expect(createSyncBridge(), isA<NoSyncBridge>());
    });
  });

  group('MethodChannelSyncBridge', () {
    test('take: geçerli yanıt okunur; bozuk öğeler atlanır', () async {
      MethodCall? seen;
      messenger.setMockMethodCallHandler(channel, (c) async {
        seen = c;
        return {
          'token': 't-1',
          'records': [
            {'type': 'task', 'id': 'a1', 'payload': '{}'},
            'metin',
            42,
          ],
          'conflicts': [
            {'type': 'note', 'id': 'n1'},
          ],
          'removedZones': ['list-work', 7],
          'sent': ['task:a2'],
          'failed': [
            {'key': 'task:a3', 'code': 'quota'},
            {'key': 'task:a4'},
            'x',
          ],
          'account': 'switched',
        };
      });
      final batch = await MethodChannelSyncBridge().take(max: 9999);
      expect(seen!.method, 'take');
      expect(seen!.arguments, {'max': 500});
      expect(batch.token, 't-1');
      expect(batch.records, [
        {'type': 'task', 'id': 'a1', 'payload': '{}'},
      ]);
      expect(batch.conflicts.single['id'], 'n1');
      expect(batch.removedZones, ['list-work']);
      expect(batch.sent, ['task:a2']);
      expect(batch.failed, [(key: 'task:a3', code: 'quota')]);
      expect(batch.account, 'switched');
      expect(batch.isEmpty, isFalse);
    });

    test('take: bozuk yanıt (liste yerine dizgi, eksik token, hata) boş toplu iş sayar ve istisna atmaz', () async {
      final answers = <Object? Function()>[
        () => 'records',
        () => {
          'records': [
            {'type': 'task', 'id': 'a1'},
          ],
        },
        () => {
          'token': '',
          'sent': ['task:a1'],
        },
        () => {'token': 5},
        () => null,
        () => throw PlatformException(code: 'failed'),
      ];
      for (var i = 0; i < answers.length; i++) {
        messenger.setMockMethodCallHandler(channel, (c) async => answers[i]());
        final batch = await MethodChannelSyncBridge().take();
        expect(batch.isEmpty, isTrue, reason: '#$i');
        expect(batch.token, '', reason: '#$i');
      }
      // A valid token with garbage fields: still acked by the caller, but empty.
      messenger.setMockMethodCallHandler(
        channel,
        (c) async => {'records': 'liste değil', 'token': 't', 'account': 'x'},
      );
      final odd = await MethodChannelSyncBridge().take();
      expect(odd.token, 't');
      expect(odd.records, isEmpty);
      expect(odd.account, isNull);
    });

    test('kanal yoksa (MissingPlugin) take boş, start bilinmeyen hesap döner', () async {
      final b = MethodChannelSyncBridge();
      expect((await b.take()).isEmpty, isTrue);
      final st = await b.start(enabled: true);
      expect(st.account, CloudAccount.unknown);
      expect(st.error, 'failed');
    });

    test('start ve status: durum okunur; bozuk alanlar varsayılana düşer', () async {
      final calls = <MethodCall>[];
      final last = DateTime.utc(2026, 11, 27, 9);
      messenger.setMockMethodCallHandler(channel, (c) async {
        calls.add(c);
        return c.method == 'start'
            ? {
                'account': 'available',
                'me': '_abc',
                'pending': 3,
                'lastSync': last.millisecondsSinceEpoch,
                'error': 'quota',
              }
            : {'account': 'galaxy', 'me': 4, 'pending': -2, 'lastSync': 'dün', 'error': 'disk'};
      });
      final b = MethodChannelSyncBridge();
      final st = await b.start(enabled: false);
      expect(calls.single.arguments, {'enabled': false});
      expect(st.account, CloudAccount.available);
      expect(st.me, '_abc');
      expect(st.pending, 3);
      expect(st.lastSync, last);
      expect(st.lastSync!.isUtc, isTrue);
      expect(st.error, 'quota');

      final bad = await b.status();
      expect(bad.account, CloudAccount.unknown);
      expect(bad.me, '');
      expect(bad.pending, 0);
      expect(bad.lastSync, isNull);
      expect(bad.error, 'failed');
    });

    test('push, erase, eraseZones, ack, setEnabled kanal sözleşmesine uyar', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (c) async {
        calls.add(c);
        return null;
      });
      final b = MethodChannelSyncBridge();
      final r = SyncRecord(type: RecordType.list, id: 'work', zone: ZoneRef.forList('work'), updatedAt: updated);
      await b.push([r]);
      await b.erase([(type: RecordType.task, id: 'a1', zone: ZoneRef.forList('home'))]);
      await b.eraseZones([ZoneRef.forList('home'), ZoneRef.personal]);
      await b.ack('t-9');
      await b.setEnabled(true);
      await b.syncNow();
      await b.deleteCloudData();
      await b.reset();
      expect(calls.map((c) => c.method), [
        'push',
        'erase',
        'eraseZones',
        'ack',
        'setEnabled',
        'syncNow',
        'deleteCloudData',
        'reset',
      ]);
      expect(calls[0].arguments, {
        'records': [r.toWire()],
      });
      expect(calls[1].arguments, {
        'refs': [
          {'type': 'task', 'id': 'a1', 'zone': 'list-home'},
        ],
      });
      expect(calls[2].arguments, {
        'zones': ['list-home', 'personal'],
      });
      expect(calls[3].arguments, {'token': 't-9'});
      expect(calls[4].arguments, {'enabled': true});
    });

    test('refetch kanal sözleşmesine uyar; boş liste kanala gitmez (dördüncü son düzeltme F2)', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (c) async {
        calls.add(c);
        return null;
      });
      final b = MethodChannelSyncBridge();
      await b.refetch(const []);
      await b.refetch([(type: RecordType.list, id: 'P1', zone: ZoneRef.forList('P1'))]);
      expect(calls.map((c) => c.method), ['refetch']);
      expect(calls.single.arguments, {
        'refs': [
          {'type': 'list', 'id': 'P1', 'zone': 'list-P1'},
        ],
      });
    });

    test('Swift → Dart signal yalnız inbox ve status için iletilir', () async {
      final b = MethodChannelSyncBridge();
      final got = <String>[];
      b.onSignal = got.add;
      Future<void> send(String method, Object? args) async {
        final data = const StandardMethodCodec().encodeMethodCall(MethodCall(method, args));
        await messenger.handlePlatformMessage(channel.name, data, (_) {});
      }

      await send('signal', 'inbox');
      await send('signal', 'status');
      await send('signal', 'other');
      await send('signal', 3);
      await send('unknown', 'inbox');
      expect(got, ['inbox', 'status']);
      b.onSignal = null;
      await send('signal', 'inbox');
      expect(got, ['inbox', 'status']);
    });
  });

  group('FakeSyncBridge', () {
    test('kayıtları tutar; take ack gelene kadar aynı toplu işi verir', () async {
      final b = FakeSyncBridge();
      final got = <String>[];
      b.onSignal = got.add;
      b.signal('inbox');
      expect(got, ['inbox']);
      b.inbox.add(const IncomingBatch(token: 'a', sent: ['task:1']));
      expect((await b.take()).token, 'a');
      expect((await b.take()).token, 'a');
      await b.ack('a');
      expect(b.acked, ['a']);
      expect((await b.take()).isEmpty, isTrue);
      await b.syncNow();
      await b.reset();
      expect(b.syncNows, 1);
      expect(b.resets, 1);
    });
  });

  group('snapshotMeetings', () {
    Meeting meeting(String id, {bool open = false}) => Meeting(
      id: id,
      title: 'T',
      startedAt: DateTime(2026, 11, 27, 14),
      duration: const Duration(minutes: 5),
      locale: 'tr-TR',
      segments: const [],
      addedTaskIds: const [],
      updatedAt: DateTime(2026, 11, 27, 14, 5),
      open: open,
    );

    test('açık toplantı girmez; diğerleri personal bölgesinde', () {
      final snap = snapshotMeetings([meeting('m1'), meeting('m2', open: true)]);
      expect(snap.keys, ['meeting:m1']);
      final item = snap['meeting:m1']!;
      expect(item.zone, ZoneRef.personal);
      expect(item.json, meeting('m1').toJson());
      expect(item.createdAt, DateTime(2026, 11, 27, 14, 5));
    });
  });

  test('iCloudSync varsayılanı açık; JSON gidiş dönüşü', () {
    expect(const AppSettings().iCloudSync, isTrue);
    expect(AppSettings.fromJson(const {}).iCloudSync, isTrue);
    final off = const AppSettings().copyWith(iCloudSync: false);
    expect(off.toJson()['iCloudSync'], isFalse);
    expect(AppSettings.fromJson(off.toJson()).iCloudSync, isFalse);
    expect(off.copyWith(prediction: false).iCloudSync, isFalse);
  });

  test('Features: köprü verilmezse NoSyncBridge; sync iskeleti hep kapalı', () async {
    final app = AppController(store: MemoryStore({}), clock: () => DateTime(2026, 11, 27));
    final f = Features.local(app);
    expect(f.syncBridge, isA<NoSyncBridge>());
    expect(f.sync.status.state, SyncState.off);
    expect(f.sync.accountPrompt, isFalse);
    expect(f.sync.conflicts.copies, isEmpty);
    await f.sync.start();
    expect(f.sync.status.state, SyncState.off);

    final bridge = FakeSyncBridge();
    final g = Features(app: app, syncBridge: bridge);
    expect(g.syncBridge, same(bridge));
    await g.sync.start();
    await g.sync.syncNow();
    expect(bridge.pushed, isEmpty);
    expect(bridge.syncNows, 0);
  });

  test('ConflictLog iskeleti boştur', () async {
    final log = ConflictLog(MemoryStore({}));
    await log.load();
    expect(log.copies, isEmpty);
    expect(ConflictLog.limit, 50);
    expect(ConflictLog.storeKey, 'sync_conflicts');
  });

  test('K4 metinleri TR/EN', () {
    String all(S s) => [
      s.iCloud,
      s.syncTitle,
      s.syncOn,
      s.syncOff,
      s.syncNoAccount,
      s.syncStorageFull,
      s.syncRestricted,
      s.syncError,
      s.syncSyncing,
      s.syncLast('x'),
      s.syncPending(2),
      s.syncNow,
      s.syncEnable,
      s.syncEnableHint,
      s.syncTurnOffInfo,
      s.syncDeleteCloud,
      s.syncDeleteCloudConfirm,
      s.syncDeleteCloudDone,
      s.syncAccountChangedTitle,
      s.syncAccountChangedBody,
      s.yes,
      s.no,
      s.syncArchived,
      s.conflictsTitle,
      s.conflictsHint,
      s.conflictsEmpty,
      s.conflictCopy,
      s.syncUnsupported,
    ].join('|');
    expect(all(S.tr).split('|').every((t) => t.trim().isNotEmpty), isTrue);
    expect(S.tr.iCloud, 'iCloud');
    expect(S.en.iCloud, 'iCloud');
    expect(S.tr.syncTitle, 'iCloud eşitleme');
    expect(S.en.syncTitle, 'iCloud sync');
    expect(S.tr.syncLast('dün'), 'Son eşitleme dün');
    expect(S.en.syncLast('yesterday'), 'Last synced yesterday');
    expect(S.tr.syncPending(3), '3 değişiklik bekliyor');
    expect(S.en.syncPending(3), '3 changes waiting');
    expect(S.tr.yes, 'Evet');
    expect(S.en.no, 'No');
    expect(S.tr.syncError, 'Eşitlenemedi; yeniden denenecek.');
    expect(S.en.syncUnsupported, 'iCloud sync works on iPhone and iPad only.');
    expect(
      S.tr.syncDeleteCloudConfirm,
      "iCloud'daki bütün Pamnot verileri silinir ve bu işlem geri alınamaz. Bu cihazdaki veriler kalır; eşitleme kapanır. Diğer cihazlarındaki kopyalar o cihazlarda kalır.",
    );
    expect(
      S.en.syncAccountChangedBody,
      "Upload the data on this device to the new account? If you say No, this data is archived on the device and the new account's data is downloaded.",
    );
    expect(S.en.conflictsHint, 'The losing versions of records changed on two devices at once (last 50).');
    expect(S.tr.syncSyncing, 'Eşitleniyor…');
    expect(
      S.tr.syncEnableHint,
      'Listeler, görevler, notlar, anımsatıcılar, alışkanlıklar ve toplantı notları cihazların arasında eşitlenir. Ayarlar bu cihazda kalır.',
    );
  });
}
