import Flutter
import Foundation
import UIKit

/// iCloud sync for lib/features/sync/sync_bridge.dart, channel 'app.pamnot/sync'. This file only
/// checks the arguments (Dart is not trusted) and hands the call to `PamnotSyncEngine`.
///
/// - `start {enabled}` → `{account, me, pending, lastSync?, error?}`; `status` → the same.
/// - `push {records: [{type, id, zone, updatedAt, deleted, payload, asset?}]}`, at most 500.
/// - `erase {refs: [{type, id, zone}]}`; `eraseZones {zones: [String]}`.
/// - `take {max: 1...500}` → `{token, records, conflicts, removedZones, sent, failed, account?}`;
///   `ack {token}` drops what that `take` returned.
/// - `syncNow`, `setEnabled {enabled}`, `deleteCloudData`, `reset`.
/// - `refetch {refs: [{type, id, zone}]}` reads those records from iCloud again; the ones found
///   come into the inbox as an ordinary batch, the others are skipped.
/// The engine calls Dart's `signal` with "inbox" or "status". Silent pushes reach this plugin as an
/// application delegate and go to `PamnotSyncBackground`. `push` and `erase` take records of shared
/// zones (`shared:<owner>:list-<id>`) too, which go to the shared database; `eraseZones` takes only
/// private zones (a shared list is left through 'app.pamnot/share'), a shared one is `unsupported`.
final class PamnotSyncPlugin: NSObject, FlutterPlugin {
  static let shared = PamnotSyncPlugin()

  private static let maxItems = 500
  private static let maxTokenLength = 64
  private static let maxAssetBytes = 50 * 1024 * 1024

  private enum Check<Value> {
    case ok(Value)
    case bad
    /// Only `eraseZones` gets this (a shared zone).
    case shared
  }

  private var channel: FlutterMethodChannel?

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "app.pamnot/sync", binaryMessenger: registrar.messenger())
    shared.channel = channel
    registrar.addMethodCallDelegate(shared, channel: channel)
    // Silent pushes (`application(_:didReceiveRemoteNotification:fetchCompletionHandler:)`).
    registrar.addApplicationDelegate(shared)
    Task {
      await PamnotSyncEngine.shared.setSignal { name in
        Task { @MainActor in PamnotSyncPlugin.shared.channel?.invokeMethod("signal", arguments: name) }
      }
    }
  }

  /// Flutter calls this on the main thread; every answer goes back on the main thread.
  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any]
    let engine = PamnotSyncEngine.shared
    switch call.method {
    case "start":
      guard let enabled = arguments?["enabled"] as? Bool else {
        return result(Self.badArgs("start needs {enabled: Bool}"))
      }
      answer(result) { Self.dictionary(await engine.start(enabled: enabled)) }
    case "status":
      answer(result) { Self.dictionary(await engine.status()) }
    case "push":
      switch Self.list(arguments?["records"], Self.wire) {
      case .bad, .shared: result(Self.badArgs("push needs {records: at most 500 valid records}"))
      case .ok(let wires): answer(result) { try await engine.push(wires) }
      }
    case "erase":
      switch Self.list(arguments?["refs"], Self.ref) {
      case .bad, .shared: result(Self.badArgs("erase needs {refs: at most 500 of {type, id, zone}}"))
      case .ok(let refs): answer(result) { try await engine.erase(refs) }
      }
    case "refetch":
      switch Self.list(arguments?["refs"], Self.ref) {
      case .bad, .shared: result(Self.badArgs("refetch needs {refs: at most 500 of {type, id, zone}}"))
      case .ok(let refs): answer(result) { try await engine.refetch(refs) }
      }
    case "eraseZones":
      switch Self.list(arguments?["zones"], Self.zone) {
      case .bad: result(Self.badArgs("eraseZones needs {zones: at most 500 zone names}"))
      case .shared: result(Self.unsupported())
      case .ok(let zones): answer(result) { try await engine.eraseZones(zones) }
      }
    case "take":
      guard let max = arguments?["max"] as? Int, (1...Self.maxItems).contains(max) else {
        return result(Self.badArgs("take needs {max: 1...500}"))
      }
      answer(result) { await engine.take(max: max) }
    case "ack":
      guard let token = arguments?["token"] as? String, !token.isEmpty, token.utf8.count <= Self.maxTokenLength
      else {
        return result(Self.badArgs("ack needs {token}"))
      }
      answer(result) { try await engine.ack(token: token) }
    case "syncNow":
      answer(result) { try await engine.syncNow() }
    case "setEnabled":
      guard let enabled = arguments?["enabled"] as? Bool else {
        return result(Self.badArgs("setEnabled needs {enabled: Bool}"))
      }
      answer(result) { await engine.setEnabled(enabled) }
    case "deleteCloudData":
      answer(result) { try await engine.deleteCloudData() }
    case "reset":
      answer(result) { try await engine.reset() }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Application delegate

  /// CloudKit's silent pushes; any other notification is left to other plugins (false).
  func application(
    _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
    fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
  ) -> Bool {
    PamnotSyncBackground.handleRemoteNotification(userInfo, completion: completionHandler)
  }

  // MARK: - Answers

  /// Runs [work] off the main thread and answers with its value (nil for Void) or its error.
  private func answer<Value>(_ result: @escaping FlutterResult, _ work: @escaping () async throws -> Value) {
    Task {
      do {
        let value = try await work()
        let reply: Any? = value is Void ? nil : value
        await MainActor.run { result(reply) }
      } catch {
        let flutterError = Self.flutterError(error)
        await MainActor.run { result(flutterError) }
      }
    }
  }

  private static func flutterError(_ error: Error) -> FlutterError {
    switch error as? PamnotSyncEngine.Failure {
    case .noAccount?: return FlutterError(code: "no_account", message: "No iCloud account", details: nil)
    case .notFound?: return FlutterError(code: "not_found", message: "Nothing to acknowledge", details: nil)
    case .notRunning?: return FlutterError(code: "failed", message: "Sync is not running", details: nil)
    default: return FlutterError(code: "failed", message: "Sync failed", details: nil)
    }
  }

  private static func badArgs(_ message: String) -> FlutterError {
    FlutterError(code: "bad_args", message: message, details: nil)
  }

  private static func unsupported() -> FlutterError {
    FlutterError(code: "unsupported", message: "A shared list is left, not erased", details: nil)
  }

  private static func dictionary(_ status: PamnotSyncEngine.Status) -> [String: Any] {
    var map: [String: Any] = [
      "account": status.account, "me": status.me, "pending": status.pending,
      "initialFetchDone": status.initialFetchDone, "fetching": status.fetching,
    ]
    if let lastSync = status.lastSync { map["lastSync"] = NSNumber(value: lastSync) }
    if let error = status.error { map["error"] = error }
    return map
  }

  // MARK: - Argument checks

  /// A list of at most 500 items, each passing [check]; one bad item fails the whole call.
  private static func list<Item>(_ raw: Any?, _ check: (Any) -> Check<Item>) -> Check<[Item]> {
    guard let items = raw as? [Any], items.count <= maxItems else { return .bad }
    var checked: [Item] = []
    checked.reserveCapacity(items.count)
    var sawShared = false
    for item in items {
      switch check(item) {
      case .ok(let value): checked.append(value)
      case .shared: sawShared = true
      case .bad: return .bad
      }
    }
    return sawShared ? .shared : .ok(checked)
  }

  private static func zone(_ raw: Any) -> Check<String> {
    guard let name = raw as? String else { return .bad }
    switch SyncZone.kind(of: name) {
    case .privateZone: return .ok(name)
    case .shared: return .shared
    case .invalid: return .bad
    }
  }

  /// A record of a private or a shared zone.
  private static func ref(_ raw: Any) -> Check<SyncRef> {
    guard let map = raw as? [String: Any], let type = map["type"] as? String, let id = map["id"] as? String,
      let zone = map["zone"] as? String, let ref = SyncRef(type: type, id: id, zone: zone)
    else { return .bad }
    return .ok(ref)
  }

  private static func wire(_ raw: Any) -> Check<SyncWire> {
    guard case .ok(let ref) = ref(raw) else { return .bad }
    guard let map = raw as? [String: Any], let updatedAt = map["updatedAt"] as? Int,
      let deleted = map["deleted"] as? Bool, let payload = map["payload"] as? String
    else { return .bad }
    var asset: String?
    if let rawAsset = map["asset"], !(rawAsset is NSNull) {
      guard let path = rawAsset as? String, let url = assetURL(path) else { return .bad }
      asset = url.path
    }
    guard let wire = SyncWire(
      ref: ref, updatedAt: Int64(updatedAt), deleted: deleted, payload: payload, asset: asset)
    else { return .bad }
    return .ok(wire)
  }

  /// An existing regular file of at most 50 MB inside the app's tmp or Caches folder, after
  /// `..` and symbolic links are resolved; nil otherwise.
  private static func assetURL(_ path: String) -> URL? {
    guard path.hasPrefix("/"), path.utf8.count <= 4096 else { return nil }
    let url = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
    let roots = [FileManager.default.temporaryDirectory, URL.cachesDirectory].map {
      $0.standardizedFileURL.resolvingSymlinksInPath().path
    }
    let inside = roots.contains { root in
      let folder = root.hasSuffix("/") ? root : root + "/"
      return url.path.hasPrefix(folder)
    }
    guard inside, let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
      values.isRegularFile == true, let size = values.fileSize, size <= maxAssetBytes
    else { return nil }
    return url
  }
}

