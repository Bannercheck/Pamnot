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

  /// What `present` saved before the sheet opened: the share, whether it was created then, and the
  /// people it added.
  private struct PreparedShare {
    let share: CKShare
    let created: Bool
    let added: [CKShare.Participant]
  }

  @MainActor
  private func present(zone: String, title: String, invites: [CKUserIdentity.LookupInfo], result: @escaping FlutterResult) async {
    let prepared: PreparedShare
    do {
      try await requireAccount()
      prepared = try await preparedShare(zoneID: SyncZone.id(zone), title: title, invites: invites)
    } catch {
      busy = false
      return result(outcomeOrError(error))
    }
    guard let presenter = Self.topViewController() else {
      busy = false
      await discardCancelled(prepared)
      return result("failed")
    }
    let session = ShareSheetSession(title: title) { [weak self] outcome in
      self?.sheetSession = nil
      self?.busy = false
      if outcome != "cancelled" {
        self?.signalShares()
      } else {
        Task { @MainActor [weak self] in await self?.discardCancelled(prepared) }
      }
      result(outcome)
    }
    let controller = ShareSheetController(share: prepared.share, container: container)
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
  ) async throws -> PreparedShare {
    let database = container.privateCloudDatabase
    let existing = try await existingShare(zoneID, in: database)
    let share = existing ?? CKShare(recordZoneID: zoneID)
    share.publicPermission = .none
    share[CKShare.SystemFieldKey.title] = title as CKRecordValue
    var added: [CKShare.Participant] = []
    for participant in try await lookUp(invites) where !share.participants.contains(where: { Self.same($0, participant) }) {
      participant.permission = .readWrite
      share.addParticipant(participant)
      added.append(participant)
    }
    let saved = try await database.modifyRecords(saving: [share], deleting: []).saveResults[share.recordID]
    guard case .success(let record)? = saved, let savedShare = record as? CKShare else {
      if case .failure(let error)? = saved { throw error }
      throw Failure.failed
    }
    return PreparedShare(share: savedShare, created: existing == nil, added: added)
  }

  /// The sheet closed without a save or a stop: what `present` saved before it opened is taken
  /// back, so the list does not stay shared, or people stay invited, without the user's say. A
  /// share created for this sheet is deleted; people added for it who have not accepted are removed.
  @MainActor
  private func discardCancelled(_ prepared: PreparedShare) async {
    let database = container.privateCloudDatabase
    do {
      if prepared.created {
        _ = try await database.modifyRecords(saving: [], deleting: [prepared.share.recordID])
        Self.log.info("cancelled share deleted")
        return
      }
      guard !prepared.added.isEmpty,
        let share = try await existingShare(prepared.share.recordID.zoneID, in: database)
      else { return }
      let pending = share.participants.filter { participant in
        participant.acceptanceStatus == .pending && prepared.added.contains(where: { Self.same($0, participant) })
      }
      guard !pending.isEmpty else { return }
      for participant in pending { share.removeParticipant(participant) }
      _ = try await database.modifyRecords(saving: [share], deleting: [])
      Self.log.info("cancelled invitations removed: \(pending.count, privacy: .public)")
    } catch {
      Self.log.error("cancelled share not taken back \((error as? CKError)?.code.rawValue ?? -1, privacy: .public)")
    }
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
