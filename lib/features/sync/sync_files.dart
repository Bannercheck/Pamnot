import 'sync_files_io.dart' if (dart.library.js_interop) 'sync_files_web.dart' as platform;

/// Writes a note's encoded ink to a file in the temporary directory, for the
/// sync bridge to send as an asset. Returns its path; null on web, for an id
/// that is not a plain file name, or when the write fails.
Future<String?> writeInkTemp(String noteId, String encoded) => platform.writeInkTemp(noteId, encoded);

/// Reads an asset the sync bridge received, as text. Only a regular file
/// under the temporary or cache directory (after links are resolved) and of
/// at most [maxBytes] is read; anything else, and any failure, is null.
Future<String?> readAsset(String path, {int maxBytes = 50 * 1024 * 1024}) =>
    platform.readAsset(path, maxBytes: maxBytes);
