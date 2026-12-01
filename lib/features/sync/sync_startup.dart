import 'package:flutter/scheduler.dart';

import 'sync_controller.dart';

/// Starts [sync] once the first frame is out and [ready] reports that the
/// meetings were read. When they could not be read ([ready] is false) sync
/// does not start, so an empty meeting list is never sent as deletions.
Future<void> startSyncAfterFirstFrame(SyncController sync, Future<bool> ready) async {
  await SchedulerBinding.instance.endOfFrame;
  if (await ready) await sync.start();
}
