part of 'sync_controller.dart';

/// The lists to recover after the lists document could not be read (fourth
/// final fix wave F1, F2). [AppController.load] then writes the mark
/// [AppController.listsRecoveryKey]; while it is there:
///
/// * every list the sync index knows is here, as a placeholder when it is
///   not here otherwise, whether or not sync starts;
/// * lists are neither scanned nor sent, so none is taken for a deletion
///   and the index forgets none;
/// * the first sync that runs asks iCloud for the placeholders' real
///   records again; once they came in (those not found are skipped) the
///   mark is dropped. Without iCloud, or with no list in the index, it is
///   dropped as soon as the placeholders are there.
extension _SyncRecovery on SyncController {
  /// Reads the mark once and puts the placeholders in place.
  Future<void> _recoverLists() async {
    if (_recoveryRead || _disposed || !app.loaded) return;
    _recoveryRead = true;
    var marked = true;
    try {
      marked = await app.store.read(AppController.listsRecoveryKey) != null;
    } catch (e) {
      // Kept as marked: the lists stay held until the mark can be read.
      debugPrint('Lists recovery mark unreadable: ${e.runtimeType}');
    }
    _recovering = marked || app.unreadableSlices.contains(Slice.lists);
    if (!_recovering) return;
    // No iCloud here: nothing to bring back, and the bridge is never called.
    if (!bridge.isSupported) return _endRecovery();
    await _loadOnce();
    _outbox.holdLists = true;
    app.recoverLists([
      for (final key in index.keys)
        if (splitRecordKey(key) case (type: RecordType.list, :final id) when !index[key]!.deleted) id,
    ]);
    if (_placeholderRefs().isEmpty) await _endRecovery();
  }

  /// The real records of the placeholder lists the index knows.
  List<RecordRef> _placeholderRefs() => [
    for (final l in app.lists)
      if (l.recovered)
        if (index[recordKey(RecordType.list, l.id)] case final e? when !e.deleted)
          if (tombstoneRecord(RecordType.list, l.id, e) case final t) (type: t.type, id: t.id, zone: t.zone),
  ];

  /// While recovering and syncing: asks iCloud for the placeholders' real
  /// records, takes them, then ends the recovery. A failure (it throws)
  /// keeps the mark; the next round asks again.
  Future<void> _refetchLists() async {
    if (!_recovering || !_running) return;
    final refs = _placeholderRefs();
    if (refs.isNotEmpty) {
      await bridge.refetch(refs);
      await _receive();
      // Stopped meanwhile (account change, sync off): asked again later.
      if (!_running) return;
    }
    await _endRecovery();
    // Lists are scanned again; a placeholder is never a deletion.
    _outbox.collect(all: true);
    await _send(retry: false);
  }

  /// Drops the mark and lets lists be scanned and sent again.
  Future<void> _endRecovery() async {
    try {
      await app.store.delete(AppController.listsRecoveryKey);
    } catch (e) {
      // Kept on disk: the next launch recovers again, which is harmless.
      debugPrint('Lists recovery mark not dropped: ${e.runtimeType}');
      return;
    }
    _recovering = false;
    _outbox.holdLists = false;
  }
}
