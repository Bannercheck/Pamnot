import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pamnot/features/sync/sync_files.dart';

import '../support/sync_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  final savedPrint = debugPrint;

  setUp(() {
    debugPrint = (String? m, {int? wrapWidth}) {};
    root = Directory.systemTemp.createTempSync('pamnot_sync_files');
    Directory('${root.path}/tmp').createSync();
    Directory('${root.path}/cache').createSync();
    mockPathProvider(root);
  });

  tearDown(() {
    debugPrint = savedPrint;
    clearPathProvider();
    root.deleteSync(recursive: true);
  });

  test('writeInkTemp geçici dizine yazar; readAsset aynı metni okur', () async {
    final path = await writeInkTemp('note-1', 'PINK1:abc');
    expect(path, isNotNull);
    expect(path, startsWith('${root.path}/tmp/'));
    expect(await readAsset(path!), 'PINK1:abc');
  });

  test('writeInkTemp yol parçası taşıyan kimliği yazmaz', () async {
    expect(await writeInkTemp('../evil', 'x'), isNull);
    expect(await writeInkTemp('a/b', 'x'), isNull);
    expect(await writeInkTemp('', 'x'), isNull);
  });

  test('readAsset önbellek dizinindeki dosyayı okur', () async {
    final f = File('${root.path}/cache/asset.bin')..writeAsStringSync('PINK1:zz');
    expect(await readAsset(f.path), 'PINK1:zz');
  });

  test('RF2: readAsset geçici / önbellek dizini dışındaki yolu ve 50 MB\'ı aşan dosyayı okumaz', () async {
    final outside = File('${root.path}/secret.txt')..writeAsStringSync('gizli');
    expect(await readAsset(outside.path), isNull);
    // `..` cannot climb out of an allowed directory.
    expect(await readAsset('${root.path}/tmp/../secret.txt'), isNull);
    // Nor can a link that points outside.
    final link = Link('${root.path}/tmp/link')..createSync(outside.path);
    expect(await readAsset(link.path), isNull);
    // A prefix that only looks like the directory is outside too.
    Directory('${root.path}/tmpx').createSync();
    final lookalike = File('${root.path}/tmpx/a')..writeAsStringSync('x');
    expect(await readAsset(lookalike.path), isNull);
    expect(await readAsset('relative/path'), isNull);
    expect(await readAsset('${root.path}/tmp/missing'), isNull);
    expect(await readAsset('${root.path}/tmp'), isNull);

    final big = File('${root.path}/tmp/big')..writeAsStringSync('x' * 101);
    expect(await readAsset(big.path, maxBytes: 100), isNull);
    expect(await readAsset(big.path, maxBytes: 101), 'x' * 101);

    final huge = File('${root.path}/tmp/huge');
    final raf = huge.openSync(mode: FileMode.write)
      ..setPositionSync(50 * 1024 * 1024)
      ..writeByteSync(0x41);
    raf.closeSync();
    expect(await readAsset(huge.path), isNull);
  });

  test('path_provider yoksa ikisi de null döner', () async {
    clearPathProvider();
    expect(await writeInkTemp('n', 'x'), isNull);
    expect(await readAsset('${root.path}/tmp/x'), isNull);
  });
}
