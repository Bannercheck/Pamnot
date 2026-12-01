import BackgroundTasks
import CloudKit
import UIKit
import os

/// iCloud sync while Pamnot is in the background (design §5): CloudKit's silent pushes and an app
/// refresh task about once an hour. Both call `PamnotSyncEngine` directly, so they also work when
/// the Flutter engine is not running; what they fetch waits in the inbox until Dart's `take`.
///
/// No notification permission is asked for: silent pushes do not need one. With sync off
/// (`setEnabled(false)`) neither path does any network work. Silent pushes may be delayed or
/// dropped by iOS; the app also syncs every time it comes to the foreground.
enum PamnotSyncBackground {
  private static let refreshTaskID = "app.pamnot.sync.refresh"
  private static let refreshInterval: TimeInterval = 60 * 60
  private static let container = "iCloud.app.pamnot"
  private static let log = Logger(subsystem: "app.pamnot", category: "sync")
  /// Main thread only (didFinishLaunchingWithOptions).
  private static var registered = false

  /// Call from didFinishLaunchingWithOptions: BGTaskScheduler needs the handler before launch
  /// finishes. A refresh is requested whenever the app goes to the background.
  static func registerTasks() {
    guard !registered else { return }
    registered = true
    let accepted = BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshTaskID, using: nil) { task in
      handleRefresh(task)
    }
    guard accepted else {
      return log.error("sync refresh task not registered")
    }
    NotificationCenter.default.addObserver(
      forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
    ) { _ in
      scheduleRefresh()
    }
  }

  /// For `PamnotSyncPlugin` (an application delegate). False, and nothing done, when [userInfo]
  /// is not a CloudKit notification for Pamnot's container; otherwise fetches and calls
  /// [completion] once.
  static func handleRemoteNotification(
    _ userInfo: [AnyHashable: Any], completion: @escaping (UIBackgroundFetchResult) -> Void
  ) -> Bool {
    guard let notification = CKNotification(fromRemoteNotificationDictionary: userInfo),
      notification.containerIdentifier == container
    else { return false }
    Task {
      let engine = PamnotSyncEngine.shared
      var result = UIBackgroundFetchResult.noData
      if await engine.isSyncEnabled() {
        let before = await engine.storedBatches
        if await engine.fetchNow() {
          result = await engine.storedBatches > before ? .newData : .noData
        } else {
          result = .failed
        }
      }
      let answer = result
      await MainActor.run { completion(answer) }
    }
    return true
  }

  // MARK: - App refresh

  private static func scheduleRefresh() {
    let request = BGAppRefreshTaskRequest(identifier: refreshTaskID)
    request.earliestBeginDate = Date(timeIntervalSinceNow: refreshInterval)
    do {
      try BGTaskScheduler.shared.submit(request)
    } catch {
      log.error("sync refresh not scheduled: \((error as NSError).code, privacy: .public)")
    }
  }

  /// Fetches, then sends; the expiration handler cancels the work. Completes the task once and
  /// asks for the next refresh.
  private static func handleRefresh(_ task: BGTask) {
    let work = Task { () -> Bool in
      let engine = PamnotSyncEngine.shared
      guard await engine.isSyncEnabled() else { return true }
      let fetched = await engine.fetchNow()
      guard !Task.isCancelled else { return false }
      let sent = await engine.sendNow()
      return fetched && sent
    }
    task.expirationHandler = {
      work.cancel()
    }
    Task {
      let success = await work.value
      scheduleRefresh()
      task.setTaskCompleted(success: success && !work.isCancelled)
    }
  }
}
