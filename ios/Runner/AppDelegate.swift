import Flutter
import UIKit
import UserNotifications
// Needed for FlutterLocalNotificationsPlugin.setPluginRegistrantCallback.
import flutter_local_notifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // flutter_local_notifications: FlutterAppDelegate forwards UNUserNotificationCenterDelegate
    // calls to plugins, so foreground presentation and notification taps reach the plugin.
    UNUserNotificationCenter.current().delegate = self as UNUserNotificationCenterDelegate
    // iCloud sync in the background: the refresh task must be registered before launch ends.
    // Silent pushes need no notification permission; none is asked for here.
    PamnotSyncBackground.registerTasks()
    application.registerForRemoteNotifications()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    // flutter_local_notifications: lets notification actions handled in the background isolate
    // (onDidReceiveBackgroundNotificationResponse) use other plugins.
    FlutterLocalNotificationsPlugin.setPluginRegistrantCallback { registry in
      GeneratedPluginRegistrant.register(with: registry)
    }
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // Only for the UI engine: the notification plugin's background engine must not get this.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PamnotLaunchBridge") {
      PamnotLaunchBridge.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PamnotAccessibilityBridge") {
      PamnotAccessibilityBridge.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PamnotAlarmPlugin") {
      PamnotAlarmPlugin.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PamnotPipPlugin") {
      PamnotPipPlugin.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PamnotMeetingPlugin") {
      PamnotMeetingPlugin.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PamnotSyncPlugin") {
      PamnotSyncPlugin.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PamnotSharePlugin") {
      PamnotSharePlugin.register(with: registrar)
    }
  }
}
