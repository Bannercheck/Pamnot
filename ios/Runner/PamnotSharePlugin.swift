import CloudKit
import Contacts
import ContactsUI
import Flutter
import Foundation
import UIKit
import os

/// List sharing (design §5.5) for lib/features/sharing/share_bridge.dart, channel
/// 'app.pamnot/share'. Every call comes from a user's tap in Dart; this plugin never starts
/// sharing by itself. Arguments are checked (Dart is not trusted).
///
/// - `present {zone: list-<id>, title, invite: [{email?, phone?}]}` → `"saved" | "stopped" |
///   "cancelled" | "failed"`: the system share sheet for the list's zone-wide `CKShare`, private
///   (no public link) and read-write. People in `invite` are added first when iCloud finds them.
/// - `participants {zone}` (`list-<id>` or `shared:<owner>:list-<id>`) →
///   `[{id, name, status, isOwner, isMe}]`, empty when the list is not shared.
/// - `stop {zone: list-<id>}` (the owner), `leave {zone: shared:<owner>:list-<id>}` (a participant).
/// - `pickContact` → `{name, email?, phone?}` or null: the system contact picker, only the picked
///   e-mail address or phone number is read (no address book permission).
/// Dart gets `signal("shares")` when a share changed here (accepted, stopped, left).
/// Logs carry no user text.
final class PamnotSharePlugin: NSObject, FlutterPlugin {
  static let shared = PamnotSharePlugin()

  private static let containerID = "iCloud.app.pamnot"
  private static let maxTitleLength = 500
  private static let maxInvites = 50
  private static let maxEmailLength = 254
  private static let phoneLength = 5...20
  private static let maxNameLength = 200
  private static let log = Logger(subsystem: "app.pamnot", category: "share")

  private enum Failure: Error { case noAccount, failed }

  /// Created on first use: a missing iCloud entitlement must not stop the app from launching.
  private lazy var container = CKContainer(identifier: Self.containerID)
  private var channel: FlutterMethodChannel?
  /// The share sheet or contact picker on screen (or being prepared); one at a time.
  private var busy = false
  /// Delegates UIKit holds weakly, kept while their controller is on screen.
  private var sheetSession: ShareSheetSession?
  private var pickerSession: ContactPickerSession?

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "app.pamnot/share", binaryMessenger: registrar.messenger())
    shared.channel = channel
    registrar.addMethodCallDelegate(shared, channel: channel)
  }

  /// Flutter calls this on the main thread; every answer goes back on the main thread.
  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any]
    switch call.method {
    case "present":
      guard let zone = Self.ownListZone(arguments?["zone"]), let title = Self.title(arguments?["title"]),
        let invites = Self.invites(arguments?["invite"])
      else {
        return result(Self.badArgs("present needs {zone: list-<id>, title, invite: at most 50 of {email?, phone?}}"))
      }
      guard !busy else { return result(Self.busyError()) }
      busy = true
      Task { @MainActor in await self.present(zone: zone, title: title, invites: invites, result: result) }
    case "participants":
      guard let zone = arguments?["zone"] as? String, Self.ownListZone(zone) != nil || Self.sharedZone(zone) != nil
      else { return result(Self.badArgs("participants needs {zone}")) }
      Task { @MainActor in await self.participants(zone: zone, result: result) }
    case "stop":
      guard let zone = Self.ownListZone(arguments?["zone"]) else {
        return result(Self.badArgs("stop needs {zone: list-<id>}"))
      }
      Task { @MainActor in await self.stop(zone: zone, result: result) }
    case "leave":
      guard let zone = Self.sharedZone(arguments?["zone"]) else {
        return result(Self.badArgs("leave needs {zone: shared:<owner>:list-<id>}"))
      }
      Task { @MainActor in await self.leave(zone: zone, result: result) }
    case "pickContact":
      guard !busy else { return result(Self.busyError()) }
      busy = true
      Task { @MainActor in self.pickContact(result: result) }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Invitations (SceneDelegate)

  /// Accepts an invitation the user opened. Nothing is deleted and nothing is shared: the list
  /// then arrives through the shared database's sync engine.
  static func accept(_ metadata: CKShare.Metadata) {
    guard metadata.containerIdentifier == containerID else {
      return log.error("share invitation for another container ignored")
    }
    let operation = CKAcceptSharesOperation(shareMetadatas: [metadata])
    operation.qualityOfService = .userInitiated
    operation.acceptSharesResultBlock = { result in
      if case .failure(let error) = result {
        log.error("share accept failed \((error as? CKError)?.code.rawValue ?? -1, privacy: .public)")
      }
      Task {
        await PamnotSyncEngine.shared.fetchShared()
        await MainActor.run { PamnotSharePlugin.shared.signalShares() }
      }
    }
    shared.container.add(operation)
  }

  // MARK: - present

  @MainActor
  private func present(zone: String, title: String, invites: [CKUserIdentity.LookupInfo], result: @escaping FlutterResult) async {
    let share: CKShare
    do {
      try await requireAccount()
      share = try await preparedShare(zoneID: SyncZone.id(zone), title: title, invites: invites)
    } catch {
      busy = false
      return result(outcomeOrError(error))
    }
    guard let presenter = Self.topViewController() else {
      busy = false
      return result("failed")
    }
    let session = ShareSheetSession(title: title) { [weak self] outcome in
      self?.sheetSession = nil
      self?.busy = false
      if outcome != "cancelled" { self?.signalShares() }
      result(outcome)
    }
    let controller = ShareSheetController(share: share, container: container)
    controller.availablePermissions = [.allowPrivate, .allowReadWrite]
    controller.delegate = session
    controller.onDismiss = { [weak session] in session?.dismissed() }
    if let popover = controller.popoverPresentationController {
      let bounds = presenter.view.bounds
      popover.sourceView = presenter.view
      popover.sourceRect = CGRect(x: bounds.midX, y: bounds.midY, width: 0, height: 0)
      popover.permittedArrowDirections = []
    }
    sheetSession = session
    presenter.present(controller, animated: true)
  }

  /// The zone's share, created when there is none (private: no public link), with [invites]
  /// that iCloud finds added as read-write participants, saved.
  private func preparedShare(
    zoneID: CKRecordZone.ID, title: String, invites: [CKUserIdentity.LookupInfo]
  ) async throws -> CKShare {
    let database = container.privateCloudDatabase
    let share = try await existingShare(zoneID, in: database) ?? CKShare(recordZoneID: zoneID)
    share.publicPermission = .none
    share[CKShare.SystemFieldKey.title] = title as CKRecordValue
    for participant in try await lookUp(invites) where !share.participants.contains(where: { Self.same($0, participant) }) {
      participant.permission = .readWrite
      share.addParticipant(participant)
    }
    let saved = try await database.modifyRecords(saving: [share], deleting: []).saveResults[share.recordID]
    guard case .success(let record)? = saved, let savedShare = record as? CKShare else {
      if case .failure(let error)? = saved { throw error }
      throw Failure.failed
    }
    return savedShare
  }

  /// The participants iCloud finds for [infos]; the ones it does not find are skipped.
  private func lookUp(_ infos: [CKUserIdentity.LookupInfo]) async throws -> [CKShare.Participant] {
    guard !infos.isEmpty else { return [] }
    let found = FoundParticipants()
    return try await withCheckedThrowingContinuation { continuation in
      let operation = CKFetchShareParticipantsOperation(userIdentityLookupInfos: infos)
      operation.qualityOfService = .userInitiated
      operation.perShareParticipantResultBlock = { _, result in
        if case .success(let participant) = result { found.append(participant) }
      }
      operation.fetchShareParticipantsResultBlock = { result in
        switch result {
        case .success: continuation.resume(returning: found.all)
        case .failure(let error) where (error as? CKError)?.code == .partialFailure:
          continuation.resume(returning: found.all)
        case .failure(let error): continuation.resume(throwing: error)
        }
      }
      container.add(operation)
    }
  }

  // MARK: - participants, stop, leave

  @MainActor
  private func participants(zone: String, result: @escaping FlutterResult) async {
    do {
      try await requireAccount()
      let database = Self.sharedZone(zone) == nil ? container.privateCloudDatabase : container.sharedCloudDatabase
      guard let share = try await existingShare(SyncZone.id(zone), in: database) else { return result([Any]()) }
      let me = try? await container.userRecordID().recordName
      result(share.participants.map { Self.describe($0, in: share, me: me) })
    } catch {
      result(Self.flutterError(error))
    }
  }

  /// Deletes the list's share in the private database; the owner's list stays as it is.
  @MainActor
  private func stop(zone: String, result: @escaping FlutterResult) async {
    do {
      try await requireAccount()
      let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: SyncZone.id(zone))
      do { _ = try await container.privateCloudDatabase.deleteRecord(withID: shareID) } catch let error as CKError
        where error.code == .unknownItem || error.code == .zoneNotFound {}
      Self.log.info("share stopped")
      signalShares()
      result(nil)
    } catch {
      result(Self.flutterError(error))
    }
  }

  /// Removes the shared list's zone from this user's shared database (`PamnotSyncEngine`).
  @MainActor
  private func leave(zone: String, result: @escaping FlutterResult) async {
    do {
      try await PamnotSyncEngine.shared.leaveSharedZone(zone)
      signalShares()
      result(nil)
    } catch {
      result(Self.flutterError(error))
    }
  }

  private func existingShare(_ zoneID: CKRecordZone.ID, in database: CKDatabase) async throws -> CKShare? {
    let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zoneID)
    do {
      return try await database.record(for: shareID) as? CKShare
    } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
      return nil
    }
  }

  private func requireAccount() async throws {
    guard try await container.accountStatus() == .available else { throw Failure.noAccount }
  }

  // MARK: - pickContact

  @MainActor
  private func pickContact(result: @escaping FlutterResult) {
    guard let presenter = Self.topViewController() else {
      busy = false
      return result(nil)
    }
    let session = ContactPickerSession { [weak self] picked in
      self?.pickerSession = nil
      self?.busy = false
      result(picked)
    }
    let picker = CNContactPickerViewController()
    picker.displayedPropertyKeys = [CNContactEmailAddressesKey, CNContactPhoneNumbersKey]
    picker.delegate = session
    pickerSession = session
    presenter.present(picker, animated: true)
  }

  /// `{name, email}` or `{name, phone}` from the one property the user picked; nil when it is not
  /// a usable address or number.
  fileprivate static func member(from property: CNContactProperty) -> [String: Any]? {
    var map: [String: Any] = ["name": displayName(property.contact)]
    if property.key == CNContactEmailAddressesKey, let raw = property.value as? String,
      let email = email(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    {
      map["email"] = email
    } else if property.key == CNContactPhoneNumbersKey, let number = property.value as? CNPhoneNumber,
      let phone = phone(normalizedPhone(number.stringValue))
    {
      map["phone"] = phone
    } else {
      return nil
    }
    return map
  }

  private static func displayName(_ contact: CNContact) -> String {
    guard contact.areKeysAvailable([CNContactFormatter.descriptorForRequiredKeys(for: .fullName)]),
      let name = CNContactFormatter.string(from: contact, style: .fullName)
    else { return "" }
    return String(name.prefix(maxNameLength))
  }

  /// `+90 (555) 123-45-67` → `+905551234567`: a leading `+` and the digits.
  private static func normalizedPhone(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let digits = trimmed.unicodeScalars.filter { $0.isASCII && CharacterSet.decimalDigits.contains($0) }
    return (trimmed.hasPrefix("+") ? "+" : "") + String(digits)
  }

  // MARK: - Signals and answers

  @MainActor
  private func signalShares() {
    channel?.invokeMethod("signal", arguments: "shares")
  }

  /// A failed preparation: no account is an error, anything else the `failed` outcome.
  private func outcomeOrError(_ error: Error) -> Any {
    let flutterError = Self.flutterError(error)
    return flutterError.code == "no_account" ? flutterError : "failed"
  }

  private static func flutterError(_ error: Error) -> FlutterError {
    let noAccount = (error as? Failure) == .noAccount || (error as? PamnotSyncEngine.Failure) == .noAccount
      || (error as? CKError)?.code == .notAuthenticated
    if noAccount { return FlutterError(code: "no_account", message: "No iCloud account", details: nil) }
    log.error("share call failed \((error as? CKError)?.code.rawValue ?? -1, privacy: .public)")
    return FlutterError(code: "failed", message: "Sharing failed", details: nil)
  }

  private static func badArgs(_ message: String) -> FlutterError {
    FlutterError(code: "bad_args", message: message, details: nil)
  }

  private static func busyError() -> FlutterError {
    FlutterError(code: "busy", message: "A share sheet or contact picker is open", details: nil)
  }

  // MARK: - Participants

  private static func describe(_ participant: CKShare.Participant, in share: CKShare, me: String?) -> [String: Any] {
    let identity = participant.userIdentity
    let recordName = identity.userRecordID?.recordName ?? ""
    let isMe = share.currentUserParticipant?.isEqual(participant) == true || recordName == CKCurrentUserDefaultName
    // The current user shows up as `__defaultOwner__`; Dart compares the real record name.
    let id = recordName == CKCurrentUserDefaultName ? (me ?? "") : recordName
    let formatted = identity.nameComponents.map { PersonNameComponentsFormatter().string(from: $0) } ?? ""
    let name = !formatted.isEmpty
      ? formatted : identity.lookupInfo?.emailAddress ?? identity.lookupInfo?.phoneNumber ?? ""
    let status: String
    switch participant.acceptanceStatus {
    case .accepted: status = "accepted"
    case .removed: status = "removed"
    default: status = "pending"
    }
    return ["id": id, "name": name, "status": status, "isOwner": participant.role == .owner, "isMe": isMe]
  }

  private static func same(_ a: CKShare.Participant, _ b: CKShare.Participant) -> Bool {
    let left = a.userIdentity, right = b.userIdentity
    if let id = left.userRecordID, id == right.userRecordID { return true }
    if let email = left.lookupInfo?.emailAddress, email == right.lookupInfo?.emailAddress { return true }
    if let phone = left.lookupInfo?.phoneNumber, phone == right.lookupInfo?.phoneNumber { return true }
    return false
  }

  // MARK: - Argument checks

  /// A list zone of this user's private database: `list-<id>`.
  private static func ownListZone(_ raw: Any?) -> String? {
    guard let zone = raw as? String, SyncZone.kind(of: zone) == .privateZone, zone != SyncZone.personal
    else { return nil }
    return zone
  }

  /// A list shared with this user: `shared:<owner>:list-<id>`.
  private static func sharedZone(_ raw: Any?) -> String? {
    guard let zone = raw as? String, SyncZone.kind(of: zone) == .shared else { return nil }
    return zone
  }

  private static func title(_ raw: Any?) -> String? {
    guard let title = raw as? String, title.utf16.count <= maxTitleLength else { return nil }
    return title
  }

  /// At most 50 people, each with a valid e-mail address or phone number (the e-mail address is
  /// looked up when there are both); nil when anything is off.
  private static func invites(_ raw: Any?) -> [CKUserIdentity.LookupInfo]? {
    guard let items = raw as? [Any], items.count <= maxInvites else { return nil }
    var infos: [CKUserIdentity.LookupInfo] = []
    for item in items {
      guard let map = item as? [String: Any] else { return nil }
      let rawEmail = map["email"], rawPhone = map["phone"]
      if rawEmail != nil && email(rawEmail) == nil { return nil }
      if rawPhone != nil && phone(rawPhone) == nil { return nil }
      if let address = email(rawEmail) {
        infos.append(CKUserIdentity.LookupInfo(emailAddress: address))
      } else if let number = phone(rawPhone) {
        infos.append(CKUserIdentity.LookupInfo(phoneNumber: number))
      } else {
        return nil
      }
    }
    return infos
  }

  /// Contains `@`, at most 254 characters.
  private static func email(_ raw: Any?) -> String? {
    guard let email = raw as? String, email.contains("@"), email.utf8.count <= maxEmailLength else { return nil }
    return email
  }

  /// An optional leading `+` and digits, 5 to 20 characters in all.
  private static func phone(_ raw: Any?) -> String? {
    guard let phone = raw as? String, phoneLength.contains(phone.utf8.count) else { return nil }
    let digits = phone.hasPrefix("+") ? phone.utf8.dropFirst() : phone.utf8[...]
    guard !digits.isEmpty, digits.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
    return phone
  }

  // MARK: - Presenting

  /// The view controller on top of the key window, to present from.
  @MainActor
  private static func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let windows = scenes.flatMap(\.windows)
    var top = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController
    while let next = top?.presentedViewController { top = next }
    return top
  }
}

/// The participants a lookup found; its callbacks run on CloudKit's queue.
private final class FoundParticipants: @unchecked Sendable {
  private let lock = NSLock()
  private var items: [CKShare.Participant] = []

  func append(_ participant: CKShare.Participant) {
    lock.lock()
    defer { lock.unlock() }
    items.append(participant)
  }

  var all: [CKShare.Participant] {
    lock.lock()
    defer { lock.unlock() }
    return items
  }
}

/// The share sheet; tells its session when it is gone from the screen.
private final class ShareSheetController: UICloudSharingController {
  var onDismiss: (() -> Void)?

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isBeingDismissed || presentingViewController == nil else { return }
    onDismiss?()
    onDismiss = nil
  }
}

/// How one share sheet ended: answered once, when the sheet is gone. A stop is final; otherwise
/// the last save or failure counts; closing without either is `cancelled`.
private final class ShareSheetSession: NSObject, UICloudSharingControllerDelegate {
  private let title: String
  private var finish: ((String) -> Void)?
  private var outcome: String?

  init(title: String, finish: @escaping (String) -> Void) {
    self.title = title
    self.finish = finish
  }

  func itemTitle(for csc: UICloudSharingController) -> String? {
    title
  }

  func cloudSharingController(_ csc: UICloudSharingController, failedToSaveShareWithError error: Error) {
    if outcome != "stopped" { outcome = "failed" }
  }

  func cloudSharingControllerDidSaveShare(_ csc: UICloudSharingController) {
    if outcome != "stopped" { outcome = "saved" }
  }

  func cloudSharingControllerDidStopSharing(_ csc: UICloudSharingController) {
    outcome = "stopped"
  }

  func dismissed() {
    finish?(outcome ?? "cancelled")
    finish = nil
  }
}

/// The contact picker: answers once, with the picked person or nil.
private final class ContactPickerSession: NSObject, CNContactPickerDelegate {
  private var finish: (([String: Any]?) -> Void)?

  init(finish: @escaping ([String: Any]?) -> Void) {
    self.finish = finish
  }

  func contactPicker(_ picker: CNContactPickerViewController, didSelect contactProperty: CNContactProperty) {
    answer(PamnotSharePlugin.member(from: contactProperty))
  }

  func contactPickerDidCancel(_ picker: CNContactPickerViewController) {
    answer(nil)
  }

  private func answer(_ picked: [String: Any]?) {
    finish?(picked)
    finish = nil
  }
}
