import CloudKit
import CryptoKit
import Foundation

/// The sync engine's files (design §5.7), in `Application Support/pamnot-sync/`: excluded from
/// backups and readable after the first unlock, so a silent push can be handled while locked.
///
/// - `state-private.json`, `state-shared.json`: each engine's `CKSyncEngine.State.Serialization`
///   (the private database's and the shared database's).
/// - `outbox/<sha256>.json`: a record waiting to be sent, in the wire form; `.ink` is a copy of
///   its ink and `.payload` its payload when that goes as an asset.
/// - `sysfields/<sha256>`: the record's CloudKit system fields (its change tag).
/// - `inbox/<20 digits>.json`: batches for Dart, oldest first.
/// - `zones.json`: the zones known to exist in iCloud.
/// - `background.json`: whether sync is on and whether sending waits for an account decision,
///   for the background paths that run without Dart (`PamnotSyncBackground`).
///
/// Files are named after the SHA-256 of `<zone>/<recordName>` (`<zone>` as `SyncZone.name(of:)`
/// gives it), never after user text. Only
/// `outbox/` and `inbox/` hold user text. Incoming ink is copied to `Caches/pamnot-sync/in/`.
/// Not thread-safe: only `PamnotSyncEngine` (an actor) uses it.
final class PamnotSyncStore {
  enum Failure: Error { case unreadable }

  private static let privateStateFile = "state-private.json"
  private static let sharedStateFile = "state-shared.json"
  private static let zonesFile = "zones.json"
  private static let heldZonesFile = "held-zones.json"
  private static let backgroundFile = "background.json"
  private static let inboxDigits = 20
  /// An incoming ink file larger than this is not passed on.
  static let maxAssetBytes = 50 * 1024 * 1024

  private let files = FileManager.default
  private let base = URL.applicationSupportDirectory.appendingPathComponent("pamnot-sync", isDirectory: true)
  private let incomingAssets = URL.cachesDirectory
    .appendingPathComponent("pamnot-sync", isDirectory: true)
    .appendingPathComponent("in", isDirectory: true)
  private var outbox: URL { base.appendingPathComponent("outbox", isDirectory: true) }
  private var sysfields: URL { base.appendingPathComponent("sysfields", isDirectory: true) }
  private var inbox: URL { base.appendingPathComponent("inbox", isDirectory: true) }
  private var prepared = false

  /// Creates the folders once; every other method calls it first.
  func prepare() throws {
    guard !prepared else { return }
    let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
    for folder in [base, outbox, sysfields, inbox, incomingAssets] {
      try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: attributes)
    }
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    var folder = base
    try folder.setResourceValues(values)
    prepared = true
  }

  // MARK: - Engine state

  func loadState(shared: Bool) -> CKSyncEngine.State.Serialization? {
    guard (try? prepare()) != nil, let data = try? Data(contentsOf: stateURL(shared: shared))
    else { return nil }
    return try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
  }

  func saveState(_ state: CKSyncEngine.State.Serialization, shared: Bool) throws {
    try prepare()
    try write(JSONEncoder().encode(state), to: stateURL(shared: shared))
  }

  private func stateURL(shared: Bool) -> URL {
    base.appendingPathComponent(shared ? Self.sharedStateFile : Self.privateStateFile)
  }

  func knownZones() -> Set<String> {
    guard let data = try? Data(contentsOf: base.appendingPathComponent(Self.zonesFile)),
      let names = try? JSONDecoder().decode([String].self, from: data)
    else { return [] }
    return Set(names)
  }

  func saveKnownZones(_ zones: Set<String>) throws {
    try prepare()
    try write(JSONEncoder().encode(zones.sorted()), to: base.appendingPathComponent(Self.zonesFile))
  }

  /// Private zones deleted in iCloud (from another device, or found missing on a send) that the
  /// engine must not create again until Dart says so (`setEnabled(true)`, `reset`).
  func heldZones() -> Set<String> {
    guard let data = try? Data(contentsOf: base.appendingPathComponent(Self.heldZonesFile)),
      let names = try? JSONDecoder().decode([String].self, from: data)
    else { return [] }
    return Set(names)
  }

  func saveHeldZones(_ zones: Set<String>) throws {
    try prepare()
    try write(JSONEncoder().encode(zones.sorted()), to: base.appendingPathComponent(Self.heldZonesFile))
  }

  // MARK: - Background flags

  /// What the background paths need to know without Dart. Missing or unreadable: sync off.
  struct BackgroundFlags: Codable, Equatable {
    var enabled = false
    var sendingPaused = false
  }

  func backgroundFlags() -> BackgroundFlags {
    guard let data = try? Data(contentsOf: base.appendingPathComponent(Self.backgroundFile)),
      let flags = try? JSONDecoder().decode(BackgroundFlags.self, from: data)
    else { return BackgroundFlags() }
    return flags
  }

  func saveBackgroundFlags(_ flags: BackgroundFlags) throws {
    try prepare()
    try write(JSONEncoder().encode(flags), to: base.appendingPathComponent(Self.backgroundFile))
  }

  // MARK: - Outbox

  /// Stores [wire] to send. A new ink file replaces the old copy; without one, an ink copy not
  /// yet sent is kept, so a later text edit does not drop it.
  func saveOutbox(_ wire: SyncWire) throws {
    try prepare()
    let name = Self.fileName(wire.ref.recordID)
    let inkCopy = outbox.appendingPathComponent(name + ".ink")
    if let asset = wire.asset {
      try? files.removeItem(at: inkCopy)
      try files.copyItem(at: URL(fileURLWithPath: asset), to: inkCopy)
    }
    var map = wire.dictionary
    map.removeValue(forKey: "asset")
    let data = try JSONSerialization.data(withJSONObject: map)
    try write(data, to: outbox.appendingPathComponent(name + ".json"))
  }

  /// The record waiting to be sent and its ink copy, if any.
  func outboxEntry(for recordID: CKRecord.ID) -> (wire: SyncWire, ink: URL?)? {
    let name = Self.fileName(recordID)
    guard let data = try? Data(contentsOf: outbox.appendingPathComponent(name + ".json")),
      let map = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let wire = SyncWire(dictionary: map), wire.ref.recordID == recordID
    else { return nil }
    let ink = outbox.appendingPathComponent(name + ".ink")
    return (wire, files.fileExists(atPath: ink.path) ? ink : nil)
  }

  /// Writes [payload] to the file a `payloadAsset` is made from.
  func writePayloadAsset(_ payload: String, for recordID: CKRecord.ID) throws -> URL {
    try prepare()
    let url = outbox.appendingPathComponent(Self.fileName(recordID) + ".payload")
    try write(Data(payload.utf8), to: url)
    return url
  }

  func removeOutbox(for recordID: CKRecord.ID) {
    let name = Self.fileName(recordID)
    for suffix in [".json", ".ink", ".payload"] {
      try? files.removeItem(at: outbox.appendingPathComponent(name + suffix))
    }
  }

  /// Whether the outbox entry of [record] is the version [record] carries; nil when nothing
  /// waits to be sent for it.
  func outboxHolds(_ record: CKRecord) -> Bool? {
    guard let entry = outboxEntry(for: record.recordID) else { return nil }
    guard let version = SyncRecordCodec.version(of: record) else { return false }
    return version.updatedAt == entry.wire.updatedAt && version.deleted == entry.wire.deleted
  }

  /// Drops the outbox entry of a record iCloud got, unless Dart pushed a newer version meanwhile.
  func removeOutbox(sentAs record: CKRecord) {
    guard outboxHolds(record) == true else { return }
    removeOutbox(for: record.recordID)
  }

  /// Drops every waiting record of [zones] (the zones are being deleted).
  func removeOutbox(inZones zones: Set<String>) {
    guard let names = try? files.contentsOfDirectory(atPath: outbox.path) else { return }
    for name in names where name.hasSuffix(".json") {
      guard let data = try? Data(contentsOf: outbox.appendingPathComponent(name)),
        let map = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let zone = map["zone"] as? String, zones.contains(zone),
        let wire = SyncWire(dictionary: map)
      else { continue }
      removeOutbox(for: wire.ref.recordID)
    }
  }

  // MARK: - System fields

  func saveSystemFields(of record: CKRecord) throws {
    try prepare()
    let coder = NSKeyedArchiver(requiringSecureCoding: true)
    record.encodeSystemFields(with: coder)
    coder.finishEncoding()
    try write(coder.encodedData, to: sysfields.appendingPathComponent(Self.fileName(record.recordID)))
  }

  /// A record holding only the stored system fields of [recordID]; nil when there are none.
  func systemFields(for recordID: CKRecord.ID) -> CKRecord? {
    guard let data = try? Data(contentsOf: sysfields.appendingPathComponent(Self.fileName(recordID))),
      let coder = try? NSKeyedUnarchiver(forReadingFrom: data)
    else { return nil }
    coder.requiresSecureCoding = true
    defer { coder.finishDecoding() }
    guard let record = CKRecord(coder: coder), record.recordID == recordID else { return nil }
    return record
  }

  func removeSystemFields(for recordID: CKRecord.ID) {
    try? files.removeItem(at: sysfields.appendingPathComponent(Self.fileName(recordID)))
  }

  // MARK: - Inbox

  /// Adds a batch `{records?, conflicts?, removedZones?, sent?, failed?, account?}` after the others.
  func appendInbox(_ batch: [String: Any]) throws {
    try prepare()
    let next = (inboxNames().last.flatMap { UInt64($0.prefix(Self.inboxDigits)) } ?? 0) + 1
    let name = String(repeating: "0", count: max(0, Self.inboxDigits - String(next).count)) + String(next)
    try write(JSONSerialization.data(withJSONObject: batch), to: inbox.appendingPathComponent(name + ".json"))
  }

  /// The oldest batch with at most [limit] records and conflicts, as `take` answers it; the token
  /// is `<batch>@<count taken>`. `{token: ""}` when nothing waits. An unreadable batch is dropped.
  func takeInbox(limit: Int) -> [String: Any] {
    while let name = inboxNames().first {
      let url = inbox.appendingPathComponent(name)
      guard let data = try? Data(contentsOf: url),
        let batch = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      else {
        try? files.removeItem(at: url)
        continue
      }
      let records = batch["records"] as? [Any] ?? []
      let conflicts = batch["conflicts"] as? [Any] ?? []
      let takenRecords = Array(records.prefix(limit))
      let takenConflicts = Array(conflicts.prefix(limit - takenRecords.count))
      var answer = batch
      answer["records"] = takenRecords
      answer["conflicts"] = takenConflicts
      answer["token"] = "\(name.prefix(Self.inboxDigits))@\(takenRecords.count + takenConflicts.count)"
      return answer
    }
    return ["token": ""]
  }

  /// Drops what [token] took from the oldest batch, and the ink files of those records.
  /// False when the token does not name the oldest batch.
  func ackInbox(token: String) throws -> Bool {
    let parts = token.split(separator: "@", omittingEmptySubsequences: false)
    guard parts.count == 2, parts[0].count == Self.inboxDigits, parts[0].allSatisfy(\.isASCII),
      parts[0].allSatisfy(\.isNumber), let taken = Int(parts[1]), taken >= 0,
      let oldest = inboxNames().first, oldest == String(parts[0]) + ".json"
    else { return false }
    let url = inbox.appendingPathComponent(oldest)
    guard let data = try? Data(contentsOf: url),
      var batch = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else {
      try? files.removeItem(at: url)
      return true
    }
    var records = batch["records"] as? [Any] ?? []
    var conflicts = batch["conflicts"] as? [Any] ?? []
    let fromRecords = min(taken, records.count)
    let done = Array(records.prefix(fromRecords)) + Array(conflicts.prefix(taken - fromRecords))
    records.removeFirst(fromRecords)
    conflicts.removeFirst(min(taken - fromRecords, conflicts.count))
    for item in done {
      if let path = (item as? [String: Any])?["asset"] as? String { removeIncomingAsset(path) }
    }
    if records.isEmpty && conflicts.isEmpty {
      try files.removeItem(at: url)
    } else {
      // The rest of the batch; the small fields went with the first part.
      batch = ["records": records, "conflicts": conflicts]
      try write(JSONSerialization.data(withJSONObject: batch), to: url)
    }
    return true
  }

  /// An incoming record in the wire form, its ink copied out of CloudKit's temporary storage
  /// (`asset`); nil when it is not a readable Pamnot record.
  func incomingWire(_ record: CKRecord) -> [String: Any]? {
    guard var incoming = SyncRecordCodec.incoming(record) else { return nil }
    if let ink = incoming.ink, let path = importAsset(ink) { incoming.wire["asset"] = path }
    return incoming.wire
  }

  /// Copies an incoming ink file out of CloudKit's temporary storage; its path for the wire form.
  private func importAsset(_ source: URL) -> String? {
    guard (try? prepare()) != nil,
      let size = (try? source.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= Self.maxAssetBytes
    else { return nil }
    let target = incomingAssets.appendingPathComponent(UUID().uuidString + ".ink")
    guard (try? files.copyItem(at: source, to: target)) != nil else { return nil }
    return target.path
  }

  // MARK: - Reset

  /// Deletes the engine state, outbox, system fields, inbox, known zones and incoming ink.
  func reset() throws {
    try prepare()
    for name in try files.contentsOfDirectory(atPath: base.path)
    where (name.hasPrefix("state-") && name.hasSuffix(".json")) || name == Self.zonesFile
      || name == Self.heldZonesFile {
      try files.removeItem(at: base.appendingPathComponent(name))
    }
    for folder in [outbox, sysfields, inbox, incomingAssets] {
      for name in try files.contentsOfDirectory(atPath: folder.path) {
        try files.removeItem(at: folder.appendingPathComponent(name))
      }
    }
  }

  // MARK: - Helpers

  private func inboxNames() -> [String] {
    guard let names = try? files.contentsOfDirectory(atPath: inbox.path) else { return [] }
    return names.filter { name in
      name.count == Self.inboxDigits + 5 && name.hasSuffix(".json")
        && name.prefix(Self.inboxDigits).allSatisfy { $0.isASCII && $0.isNumber }
    }.sorted()
  }

  /// Removes an ink file this store imported; any other path is left alone.
  private func removeIncomingAsset(_ path: String) {
    let url = URL(fileURLWithPath: path).standardizedFileURL
    guard url.deletingLastPathComponent().path == incomingAssets.standardizedFileURL.path else { return }
    try? files.removeItem(at: url)
  }

  private func write(_ data: Data, to url: URL) throws {
    try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }

  private static func fileName(_ recordID: CKRecord.ID) -> String {
    let digest = SHA256.hash(data: Data("\(SyncZone.name(of: recordID.zoneID))/\(recordID.recordName)".utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
  }
}
