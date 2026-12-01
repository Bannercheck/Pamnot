import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:pamnot/data/store.dart';

import 'sync_harness.dart';

/// The set-up the sync fix tests share: a clock the test moves, a temporary
/// directory for ink and assets, captured debug prints, and the devices
/// booted in the test (disposed after it). Call [install] in `main`.
class SyncTestEnv {
  DateTime clock = start;
  late Directory files;
  final devices = <Device>[];
  final printed = <String>[];
  DebugPrintCallback? _savedPrint;

  static final start = DateTime.utc(2026, 11, 27, 12);

  DateTime now() => clock;

  void install() {
    TestWidgetsFlutterBinding.ensureInitialized();
    setUpAll(() => initializeDateFormatting());
    setUp(() {
      clock = start;
      files = Directory.systemTemp.createTempSync('pamnot_sync');
      Directory('${files.path}/tmp').createSync();
      Directory('${files.path}/cache').createSync();
      mockPathProvider(files);
      printed.clear();
      _savedPrint = debugPrint;
      debugPrint = (String? m, {int? wrapWidth}) => printed.add(m ?? '');
    });
    tearDown(() {
      if (_savedPrint case final p?) debugPrint = p;
      for (final d in devices) {
        d.dispose();
      }
      devices.clear();
      clearPathProvider();
      files.deleteSync(recursive: true);
    });
  }

  Future<Device> boot({LoggingSyncBridge? bridge, MemoryStore? store}) async {
    final d = await Device.boot(clock: now, bridge: bridge, store: store);
    devices.add(d);
    return d;
  }
}
