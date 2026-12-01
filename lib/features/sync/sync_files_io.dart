import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Note ids are uuids; anything that could be a path piece is refused.
final _fileName = RegExp(r'^[A-Za-z0-9_-]{1,128}$');

Future<String?> writeInkTemp(String noteId, String encoded) async {
  if (!_fileName.hasMatch(noteId)) return null;
  try {
    final dir = Directory('${(await getTemporaryDirectory()).path}/pamnot_sync_ink');
    await dir.create(recursive: true);
    final file = File('${dir.path}/$noteId.ink');
    await file.writeAsString(encoded, flush: true);
    return file.path;
  } catch (e) {
    debugPrint('Sync ink not written: ${e.runtimeType}');
    return null;
  }
}

Future<String?> readAsset(String path, {required int maxBytes}) async {
  if (!path.startsWith('/')) return null;
  try {
    final real = await File(path).resolveSymbolicLinks();
    if (await FileSystemEntity.type(real, followLinks: false) != FileSystemEntityType.file) return null;
    final roots = <String>[];
    for (final dir in [getTemporaryDirectory, getApplicationCacheDirectory]) {
      try {
        roots.add(await (await dir()).resolveSymbolicLinks());
      } catch (_) {
        // A directory the platform does not have allows nothing.
      }
    }
    if (!roots.any((r) => real.startsWith(r.endsWith('/') ? r : '$r/'))) return null;
    final file = await File(real).open();
    try {
      // Read one byte past the limit, so a file that grew since is caught too.
      final bytes = await file.read(maxBytes + 1);
      if (bytes.length > maxBytes) return null;
      return utf8.decode(bytes);
    } finally {
      await file.close();
    }
  } catch (e) {
    debugPrint('Sync asset unreadable: ${e.runtimeType}');
    return null;
  }
}
