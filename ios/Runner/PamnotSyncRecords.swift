import CloudKit
import Foundation

/// The six kinds of record iCloud sync carries (lib/features/sync/zone_ref.dart `RecordType`).
enum SyncRecordType: String, CaseIterable {
  case list, task, note, reminder, habit, meeting

  /// The CloudKit record type.
  var recordType: CKRecord.RecordType {
    switch self {
    case .list: return "List"
    case .task: return "Task"
    case .note: return "Note"
    case .reminder: return "Reminder"
    case .habit: return "Habit"
    case .meeting: return "Meeting"
    }
  }
}

/// Record zone names (design §5.4): `personal` or `list-<id>` in the private database;
/// `shared:<owner>:list-<id>` names a zone in the shared database.
enum SyncZone {
  enum Kind { case privateZone, shared, invalid }

  static let personal = "personal"
  private static let listPrefix = "list-"
  private static let sharedPrefix = "shared:"
  private static let maxLength = 255

  static func kind(of name: String) -> Kind {
    guard !name.isEmpty, name.utf8.count <= maxLength else { return .invalid }
    if name == personal || isListName(Substring(name)) { return .privateZone }
    guard name.hasPrefix(sharedPrefix) else { return .invalid }
    let parts = name.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 3, isToken(parts[1]), isListName(parts[2]) else { return .invalid }
    return .shared
  }

  /// The CloudKit zone [name] stands for: a zone of this user's private database, or for
  /// `shared:<owner>:list-<id>` the owner's `list-<id>` in the shared database.
  static func id(_ name: String) -> CKRecordZone.ID {
    if kind(of: name) == .shared {
      let parts = name.split(separator: ":", omittingEmptySubsequences: false)
      return CKRecordZone.ID(zoneName: String(parts[2]), ownerName: String(parts[1]))
    }
    return CKRecordZone.ID(zoneName: name, ownerName: CKCurrentUserDefaultName)
  }

  /// The inverse of [id]: a zone this user owns is named by its zone name; any other zone (one
  /// shared with this user) is `shared:<owner>:<zone name>`. Callers check the result with [kind].
  static func name(of zoneID: CKRecordZone.ID) -> String {
    zoneID.ownerName == CKCurrentUserDefaultName
      ? zoneID.zoneName : "\(sharedPrefix)\(zoneID.ownerName):\(zoneID.zoneName)"
  }

  private static func isListName(_ name: Substring) -> Bool {
    name.hasPrefix(listPrefix) && isToken(name.dropFirst(listPrefix.count))
  }

  /// Letters, digits, `_` and `-` only: keeps separators and path pieces out of zone names.
  private static func isToken(_ text: Substring) -> Bool {
    !text.isEmpty && text.utf8.allSatisfy { byte in
      (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
        || byte == 0x5F || byte == 0x2D
    }
  }
}

/// A record's identity: `recordName` is `<type>:<id>`, the key Dart uses (`task:a1`).
struct SyncRef {
  let type: SyncRecordType
  let id: String
  let zone: String

  /// The record's name in CloudKit.
  var recordName: String { "\(type.rawValue):\(id)" }
  /// The key Dart's sync index uses. It is [recordName], except for the list record of a shared
  /// zone: Dart knows that list as `shared:<owner>:<id>` (lib/features/sync/zone_ref.dart).
  var key: String {
    guard type == .list, isShared, let owner = zone.split(separator: ":").dropFirst().first else {
      return recordName
    }
    return "\(type.rawValue):shared:\(owner):\(id)"
  }
  var isShared: Bool { SyncZone.kind(of: zone) == .shared }
  var recordID: CKRecord.ID { CKRecord.ID(recordName: recordName, zoneID: SyncZone.id(zone)) }

  init?(type: String, id: String, zone: String) {
    guard let type = SyncRecordType(rawValue: type), Self.isValidID(id),
      SyncZone.kind(of: zone) != .invalid
    else { return nil }
    self.type = type
    self.id = id
    self.zone = zone
  }

  /// Reads a record ID from iCloud; nil when it is not a Pamnot record (a share record, say).
  init?(recordID: CKRecord.ID) {
    let name = recordID.recordName
    guard let colon = name.firstIndex(of: ":") else { return nil }
    self.init(
      type: String(name[..<colon]), id: String(name[name.index(after: colon)...]),
      zone: SyncZone.name(of: recordID.zoneID))
  }

  /// `^[A-Za-z0-9_.:-]{1,128}$`
  static func isValidID(_ id: String) -> Bool {
    let bytes = id.utf8
    return !bytes.isEmpty && bytes.count <= 128
      && bytes.allSatisfy { byte in
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
          || byte == 0x5F || byte == 0x2E || byte == 0x3A || byte == 0x2D
      }
  }
}

/// One record in the channel form `{type, id, zone, updatedAt, deleted, payload, asset?}`:
/// `updatedAt` in UTC milliseconds, `payload` the model's JSON, `asset` a note's ink file.
struct SyncWire {
  let ref: SyncRef
  let updatedAt: Int64
  let deleted: Bool
  let payload: String
  /// A file path; checked by the plugin before a wire is built from the channel.
  let asset: String?

  static let maxPayloadLength = 1_000_000
  /// 2100-01-01 UTC: nothing later is a real edit time.
  static let maxUpdatedAt: Int64 = 4_102_444_800_000

  init?(ref: SyncRef, updatedAt: Int64, deleted: Bool, payload: String, asset: String?) {
    guard updatedAt > 0, updatedAt <= Self.maxUpdatedAt, payload.utf16.count <= Self.maxPayloadLength
    else { return nil }
    self.ref = ref
    self.updatedAt = updatedAt
    self.deleted = deleted
    self.payload = payload
    self.asset = asset
  }

  /// Reads the form [dictionary] writes (the outbox files); nil when anything is off.
  init?(dictionary map: [String: Any]) {
    guard let type = map["type"] as? String, let id = map["id"] as? String,
      let zone = map["zone"] as? String, let ref = SyncRef(type: type, id: id, zone: zone),
      let updatedAt = (map["updatedAt"] as? NSNumber)?.int64Value, let deleted = map["deleted"] as? Bool,
      let payload = map["payload"] as? String
    else { return nil }
    self.init(ref: ref, updatedAt: updatedAt, deleted: deleted, payload: payload, asset: map["asset"] as? String)
  }

  var dictionary: [String: Any] {
    var map: [String: Any] = [
      "type": ref.type.rawValue, "id": ref.id, "zone": ref.zone,
      "updatedAt": NSNumber(value: updatedAt), "deleted": deleted, "payload": payload,
    ]
    if let asset { map["asset"] = asset }
    return map
  }
}

/// The wire form ↔ `CKRecord`. Fields: `payload` (String), `payloadAsset` (CKAsset, when the
/// payload is over 700 000 UTF-8 bytes), `ink` (CKAsset), `updatedAt` (Date), `deleted` (Int64 0/1).
enum SyncRecordCodec {
  static let maxInlinePayloadBytes = 700_000
  /// A payload asset is read only up to this size (1 000 000 UTF-16 units are at most 3 MB of UTF-8).
  private static let maxPayloadAssetBytes = 3_000_000

  private static let payloadField = "payload"
  private static let payloadAssetField = "payloadAsset"
  private static let inkField = "ink"
  private static let updatedAtField = "updatedAt"
  private static let deletedField = "deleted"

  static func needsPayloadAsset(_ wire: SyncWire) -> Bool {
    wire.payload.utf8.count > maxInlinePayloadBytes
  }

  /// The record to save: built on the stored system fields ([base]) when they belong to this
  /// record, so iCloud can tell an edit from a conflicting one. [payloadAsset] holds the payload
  /// when [needsPayloadAsset]; [ink] is the note's ink, unchanged on iCloud when nil.
  static func record(for wire: SyncWire, base: CKRecord?, payloadAsset: URL?, ink: URL?) -> CKRecord {
    let recordID = wire.ref.recordID
    let record: CKRecord
    if let base, base.recordID == recordID, base.recordType == wire.ref.type.recordType {
      record = base
    } else {
      record = CKRecord(recordType: wire.ref.type.recordType, recordID: recordID)
    }
    if let payloadAsset {
      record.setObject(nil, forKey: payloadField)
      record.setObject(CKAsset(fileURL: payloadAsset), forKey: payloadAssetField)
    } else {
      record.setObject(wire.payload as NSString, forKey: payloadField)
      record.setObject(nil, forKey: payloadAssetField)
    }
    if let ink { record.setObject(CKAsset(fileURL: ink), forKey: inkField) }
    record.setObject(Date(timeIntervalSince1970: Double(wire.updatedAt) / 1000) as NSDate, forKey: updatedAtField)
    record.setObject(NSNumber(value: Int64(wire.deleted ? 1 : 0)), forKey: deletedField)
    return record
  }

  /// `updatedAt` and `deleted` of a record this device sent.
  static func version(of record: CKRecord) -> (updatedAt: Int64, deleted: Bool)? {
    guard let date = record.object(forKey: updatedAtField) as? Date else { return nil }
    let deleted = (record.object(forKey: deletedField) as? NSNumber)?.int64Value == 1
    return (milliseconds(date), deleted)
  }

  /// A record from iCloud in the wire form, and its ink file (valid only while the event is
  /// handled). Nil when it is not a readable Pamnot record; Dart validates the rest.
  static func incoming(_ record: CKRecord) -> (wire: [String: Any], ink: URL?)? {
    guard let ref = SyncRef(recordID: record.recordID), ref.type.recordType == record.recordType,
      let version = version(of: record)
    else { return nil }
    let payload: String
    if let text = record.object(forKey: payloadField) as? String {
      payload = text
    } else if let asset = record.object(forKey: payloadAssetField) as? CKAsset, let url = asset.fileURL,
      let text = readText(url)
    {
      payload = text
    } else {
      return nil
    }
    guard let wire = SyncWire(
      ref: ref, updatedAt: version.updatedAt, deleted: version.deleted, payload: payload, asset: nil)
    else { return nil }
    let ink = (record.object(forKey: inkField) as? CKAsset)?.fileURL
    return (wire.dictionary, ink)
  }

  /// The status error Dart shows for [error]: `quota`, `network` or `failed`.
  static func statusError(_ error: Error) -> String {
    switch (error as? CKError)?.code {
    case .quotaExceeded?: return "quota"
    case .networkFailure?, .networkUnavailable?, .serviceUnavailable?, .requestRateLimited?, .zoneBusy?:
      return "network"
    default: return "failed"
    }
  }

  static func milliseconds(_ date: Date) -> Int64 {
    Int64((date.timeIntervalSince1970 * 1000).rounded())
  }

  private static func readText(_ url: URL) -> String? {
    guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
      size <= maxPayloadAssetBytes, let data = try? Data(contentsOf: url)
    else { return nil }
    return String(data: data, encoding: .utf8)
  }
}
