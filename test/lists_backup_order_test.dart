import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:pamnot/data/store.dart';
import 'package:pamnot/models/settings.dart';
import 'package:pamnot/services/reminder_scheduler.dart';
import 'package:pamnot/state/app_controller.dart';

/// A store whose backup of the unreadable lists document waits for [backup]
/// (and fails when it completes with an error).
class _SlowBackupStore extends MemoryStore {
  _SlowBackupStore(super.data);

  final backup = Completer<void>();
  final writes = <String>[];

  @override
  Future<void> write(String key, String value) async {
    if (key.startsWith('unreadable_lists_')) await backup.future;
    writes.add(key);
    return super.write(key, value);
  }
}

/// Fourth final fix wave F3: the rebuilt lists never reach disk before the
/// unreadable document is backed up; without a backup they never do.
void main() {
  setUpAll(() => initializeDateFormatting());
  final now = DateTime(2026, 11, 23, 9);
  const broken = '{"items": [{"id": "work", "name": "İş"';
  final settingsDoc = jsonEncode(const AppSettings(language: AppLanguage.tr, seeded: true).toJson());

  setUp(() {
    final saved = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {};
    addTearDown(() => debugPrint = saved);
  });

  Future<(AppController, _SlowBackupStore, Future<void>)> start() async {
    final store = _SlowBackupStore({'settings': settingsDoc, 'lists': broken, 'voice_log': '[]'});
    final app = AppController(store: store, scheduler: NoopScheduler(), clock: () => now, saveDelay: Duration.zero);
    addTearDown(app.dispose);
    final loading = app.load();
    // Let load reach the backup write.
    await Future<void>.delayed(const Duration(milliseconds: 20));
    return (app, store, loading);
  }

  test('yedek yazımı bitmeden lists belgesi yazılmaz; bitince yeniden kurulan listeler yazılır', () async {
    final (app, store, loading) = await start();
    expect(store.backup.isCompleted, isFalse);
    app.addList('Yeni');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await app.flush();
    expect(store.data['lists'], broken);
    expect(store.writes, isNot(contains('lists')));

    store.backup.complete();
    await loading;
    await app.flush();
    final backups = store.data.keys.where((k) => k.startsWith('unreadable_lists_'));
    expect(backups, hasLength(1));
    expect(store.data[backups.single], broken);
    expect(store.writes.indexOf(backups.single), lessThan(store.writes.indexOf('lists')));
    final names = [for (final l in (jsonDecode(store.data['lists']!) as Map)['items'] as List) (l as Map)['name']];
    expect(names, contains('Yeni'));
  });

  test('yedek yazılamazsa lists belgesi o oturumda hiç ezilmez', () async {
    final (app, store, loading) = await start();
    app.addList('Yeni');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    store.backup.completeError(StateError('disk full'));
    await loading;
    app.addList('Bir daha');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await app.flush();
    expect(store.data['lists'], broken);
    expect(store.writes, isNot(contains('lists')));
    expect(app.lists.map((l) => l.name), containsAll(['Yeni', 'Bir daha']));
  });
}
