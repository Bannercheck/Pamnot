import CloudKit
import Contacts
import ContactsUI
import Foundation
import UIKit

/// PamnotSharePlugin's argument checks, picked contacts, and the share sheet and contact picker
/// sessions. Arguments come from Dart and are not trusted.
extension PamnotSharePlugin {
  fileprivate static let maxTitleLength = 500
  fileprivate static let maxInvites = 50
  fileprivate static let maxEmailLength = 254
  fileprivate static let phoneLength = 5...20
  fileprivate static let maxNameLength = 200

  // MARK: - Argument checks

  /// A list zone of this user's private database: `list-<id>`.
  static func ownListZone(_ raw: Any?) -> String? {
    guard let zone = raw as? String, SyncZone.kind(of: zone) == .privateZone, zone != SyncZone.personal
    else { return nil }
    return zone
  }

  /// A list shared with this user: `shared:<owner>:list-<id>`.
  static func sharedZone(_ raw: Any?) -> String? {
    guard let zone = raw as? String, SyncZone.kind(of: zone) == .shared else { return nil }
    return zone
  }

  static func title(_ raw: Any?) -> String? {
    guard let title = raw as? String, title.utf16.count <= maxTitleLength else { return nil }
    return title
  }

  /// At most 50 people, each with a valid e-mail address or phone number (the e-mail address is
  /// looked up when there are both); nil when anything is off.
  static func invites(_ raw: Any?) -> [CKUserIdentity.LookupInfo]? {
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
  fileprivate static func email(_ raw: Any?) -> String? {
    guard let email = raw as? String, email.contains("@"), email.utf8.count <= maxEmailLength else { return nil }
    return email
  }

  /// An optional leading `+` and digits, 5 to 20 characters in all.
  fileprivate static func phone(_ raw: Any?) -> String? {
    guard let phone = raw as? String, phoneLength.contains(phone.utf8.count) else { return nil }
    let digits = phone.hasPrefix("+") ? phone.utf8.dropFirst() : phone.utf8[...]
    guard !digits.isEmpty, digits.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
    return phone
  }

  // MARK: - Picked contacts

  /// `{name, email}` or `{name, phone}` from the one property the user picked; nil when it is not
  /// a usable address or number.
  static func member(from property: CNContactProperty) -> [String: Any]? {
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

  fileprivate static func displayName(_ contact: CNContact) -> String {
    guard contact.areKeysAvailable([CNContactFormatter.descriptorForRequiredKeys(for: .fullName)]),
      let name = CNContactFormatter.string(from: contact, style: .fullName)
    else { return "" }
    return String(name.prefix(maxNameLength))
  }

  /// `+90 (555) 123-45-67` → `+905551234567`: a leading `+` and the digits.
  fileprivate static func normalizedPhone(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let digits = trimmed.unicodeScalars.filter { $0.isASCII && CharacterSet.decimalDigits.contains($0) }
    return (trimmed.hasPrefix("+") ? "+" : "") + String(digits)
  }
}

/// The participants a lookup found; its callbacks run on CloudKit's queue.
final class FoundParticipants: @unchecked Sendable {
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
final class ShareSheetController: UICloudSharingController {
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
final class ShareSheetSession: NSObject, UICloudSharingControllerDelegate {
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
final class ContactPickerSession: NSObject, CNContactPickerDelegate {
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
