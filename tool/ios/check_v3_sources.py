#!/usr/bin/env python3
"""Checks the v3 Swift sources (and v3 Dart logging) without a Mac.

Standard library only. Swift rules run after comments are removed (string literals
are also blanked for the code-shape rules):

1. Every file in V3_SWIFT exists under ios/Runner.
2. No `try!`, `as!` or postfix force unwrap (`x!`, `f()!`, `a[0]!`).
3. No `print(`, `NSLog(` or `os_log(` (logs must not carry user text).
4. No `publicCloudDatabase` (only the private and shared CloudKit databases are used).
5. Every file that adopts FlutterPlugin answers unknown methods with
   FlutterMethodNotImplemented.
6. Every `FlutterError(code: "...")` uses one of the fixed codes in ERROR_CODES.
7. REQUIRED (file -> strings that must appear) and FORBIDDEN (file -> strings that
   must not appear) tables, filled in by the v3 Swift tasks.
8. Runner.entitlements names the iCloud container iCloud.app.pamnot and CloudKit, and has
   aps-environment (CloudKit's silent pushes).
9. AppDelegate.swift registers the background sync task and remote notifications in
   didFinishLaunchingWithOptions, before it returns.

Dart: no `debugPrint(` line in lib/features/**/*.dart interpolates a value whose
name contains title, body, text, payload or name.

Prints "v3 sources ok" and exits 0 when everything holds; otherwise prints one
"FAIL ..." line per problem and exits 1.

Run from anywhere: python3 tool/ios/check_v3_sources.py
"""

import plistlib
import re
import sys
from pathlib import Path

from check_ios_config import strip_swift_comments

ROOT = Path(__file__).resolve().parents[2]
RUNNER = ROOT / "ios" / "Runner"
FEATURES = ROOT / "lib" / "features"

# Later v3 Swift tasks append their file name here.
V3_SWIFT = [
    "PamnotMeetingPlugin.swift",
    "MeetingTranscription.swift",
    "MeetingListenIntent.swift",
    "PamnotSyncPlugin.swift",
    "PamnotSyncEngine.swift",
    "PamnotSyncStore.swift",
    "PamnotSyncRecords.swift",
    "PamnotSyncEngineEvents.swift",
    "PamnotSyncBackground.swift",
    "PamnotSyncEngineSharing.swift",
    "PamnotSyncEngineRefetch.swift",
    "PamnotSharePlugin.swift",
    "PamnotShareSupport.swift",
    "SceneDelegate.swift",
]

# File name -> strings that must appear (after comments are removed).
REQUIRED = {
    # Meeting notes (design §4): the channel, iOS 26 gate, battery and suggestions.
    "PamnotMeetingPlugin.swift": [
        '"app.pamnot/meeting"',
        "#if canImport(Speech)",
        "#if canImport(FoundationModels)",
        "#available(iOS 26.0, *)",
        '"needsIos26"',
        "SystemLanguageModel",
        "@Generable",
        "isBatteryMonitoringEnabled = false",
        # A stop during setup cancels it: the microphone never opens after the user stopped.
        "setup.cancel()",
        "Task.isCancelled",
        ".startListening()",
    ],
    # The listening session the plugin drives (split out to keep each file under 400 lines).
    "MeetingTranscription.swift": [
        "#if canImport(Speech)",
        "@available(iOS 26.0, *)",
        "SpeechAnalyzer",
        "SpeechTranscriber",
        "DictationTranscriber",
        "AssetInventory",
        "supportedLocale(equivalentTo:",
        "interruptionNotification",
        "finalizeAndFinishThroughEndOfInput()",
        "setActive(false, options: .notifyOthersOnDeactivation)",
        # Setup (model download + analyzer) is separate from opening the microphone.
        "static func prepare(",
        "func startListening()",
        "Task.checkCancellation()",
    ],
    # iCloud sync (design §5): CKSyncEngine on the private database of iCloud.app.pamnot.
    "PamnotSyncEngine.swift": [
        "CKSyncEngineDelegate",
        "stateSerialization",
        '"iCloud.app.pamnot"',
        "privateCloudDatabase",
        # A batch the inbox could not take stays in memory and is tried again; its side effects
        # (system fields, outbox) wait until Dart has it.
        "private var undelivered",
        "func deliver(_ batch: [String: Any], then commit:",
        # The background paths (silent push, app refresh) work without Dart: whether sync is on
        # and whether sending waits for an account decision are kept on disk.
        "func fetchNow() async -> Bool",
        "func sendNow() async -> Bool",
        "store.saveBackgroundFlags(",
        # Accepted shares (design §6) sync through a second engine on the shared database.
        "sharedCloudDatabase",
        # The groups `erase` walks mix an engine and an optional one: the type is spelled out
        # instead of being left to inference.
        "let groups: [(CKSyncEngine?, [SyncRef])] =",
        # The status says when a full fetch finished since the engines started and whether one
        # is running: an empty inbox right after `start` is not the end of the first download.
        "let initialFetchDone: Bool",
        "let fetching: Bool",
        "var fetchedEngines: Set<ObjectIdentifier> = []",
        "var fetchingEngines: Set<ObjectIdentifier> = []",
    ],
    # The engine's events (split out to keep each file under 400 lines).
    "PamnotSyncEngineEvents.swift": [
        "extension PamnotSyncEngine",
        "func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async",
        "nextRecordZoneChangeBatch",
        "serverRecordChanged",
        "zoneNotFound",
        "accountChange",
        # A fetched record with a local version waiting to be sent goes to Dart as a conflict.
        "store.outboxHolds(",
        # Fetch start and end feed the status's initialFetchDone and fetching.
        "case .willFetchChanges:",
        "fetchingEngines.insert(ObjectIdentifier(syncEngine))",
        "fetchedEngines.insert(ObjectIdentifier(syncEngine))",
    ],
    # The sync files stay on this device, out of backups, readable after the first unlock.
    "PamnotSyncStore.swift": [
        "completeUntilFirstUserAuthentication",
        "isExcludedFromBackup",
        "encodeSystemFields",
        "func outboxHolds(_ record: CKRecord) -> Bool?",
        "func heldZones() -> Set<String>",
        "func saveHeldZones(_ zones: Set<String>) throws",
        "name == Self.heldZonesFile",
    ],
    # The channel and its eleven methods; asset paths are resolved before they are checked.
    "PamnotSyncPlugin.swift": [
        '"app.pamnot/sync"',
        '"start"',
        '"push"',
        '"erase"',
        '"eraseZones"',
        '"take"',
        '"ack"',
        '"syncNow"',
        '"status"',
        '"setEnabled"',
        '"deleteCloudData"',
        '"reset"',
        "resolvingSymlinksInPath",
        # Silent pushes reach the plugin as an application delegate.
        "registrar.addApplicationDelegate(",
        "didReceiveRemoteNotification",
        "PamnotSyncBackground.handleRemoteNotification(",
        '"initialFetchDone": status.initialFetchDone',
        '"fetching": status.fetching',
        # Placeholder lists ask for their real records again (fourth final fix wave F2).
        '"refetch"',
        "engine.refetch(refs)",
    ],
    # Reading given records again: the async per-record API, each result checked on its own;
    # what is found goes to Dart as an ordinary incoming batch (fourth final fix wave F2).
    "PamnotSyncEngineRefetch.swift": [
        "extension PamnotSyncEngine",
        "func refetch(_ refs: [SyncRef]) async throws",
        "exclusive {",
        "runningEngine()",
        ".records(for: ids)",
        "[CKRecord.ID: Result<CKRecord, Error>]",
        "case .success(let record)",
        "privateCloudDatabase",
        "sharedCloudDatabase",
        "deliverFetched(",
    ],
    # Silent pushes and the app refresh task (design §5): no Dart needed, no permission asked.
    "PamnotSyncBackground.swift": [
        "import BackgroundTasks",
        "BGTaskScheduler",
        '"app.pamnot.sync.refresh"',
        "CKNotification(fromRemoteNotificationDictionary:",
        "setTaskCompleted",
        "expirationHandler",
        "BGAppRefreshTaskRequest",
        "earliestBeginDate",
        "didEnterBackgroundNotification",
        ".fetchNow()",
        ".sendNow()",
        ".newData",
        ".noData",
        ".failed",
    ],
    # List sharing (design §6): the system share sheet, private shares only, read-write
    # participants, invitations accepted in the app, contacts picked one property at a time.
    "PamnotSharePlugin.swift": [
        '"app.pamnot/share"',
        "CKShare(recordZoneID:",
        "publicPermission = .none",
        "CKFetchShareParticipantsOperation",
        "CKAcceptSharesOperation",
        "CNContactPickerViewController",
        ".allowReadWrite",
    ],
    # The share sheet subclass and its delegate.
    "PamnotShareSupport.swift": [
        "UICloudSharingController",
        "UICloudSharingControllerDelegate",
    ],
    # Leaving a shared list deletes its zone in the shared database only.
    "PamnotSyncEngineSharing.swift": [
        "extension PamnotSyncEngine",
        "sharedCloudDatabase.modifyRecordZones(",
        "func fetchShared() async",
    ],
    # Share invitations reach the app through the scene, at launch or while it runs.
    "SceneDelegate.swift": [
        "userDidAcceptCloudKitShareWith",
        # FlutterSceneDelegate adopts UIWindowSceneDelegate, so Swift sees the protocol's
        # methods as superclass members: the acceptance method must be marked `override`.
        "override func windowScene(_ windowScene: UIWindowScene, userDidAcceptCloudKitShareWith",
        "cloudKitShareMetadata",
        "PamnotSharePlugin.accept(",
    ],
}

# File name -> {function name: strings its body must contain}.
REQUIRED_IN_FUNCTION = {
    "PamnotSyncEngine.swift": {
        # A successful sync or account check clears an old error.
        "fetchAndSend": ["lastError = nil", "fetchingEngines.removeAll()"],
        "push": ["store.heldZones()"],
        "setEnabled": ["releaseHeldZones()"],
        "releaseEngine": ["fetchedEngines.removeAll()", "fetchingEngines.removeAll()"],
        # Engines opened afresh start with no fetch running (third final fix wave F4).
        "openEngine": ["fetchingEngines.removeAll()"],
        "refreshAccount": ["lastError ="],
    },
    "PamnotSyncEngineEvents.swift": {
        # A record pushed again while it was being sent is not reported as sent; it is queued.
        "handleSent": [
            # A send that failed for a reason that also ends a fetch (network, account) clears
            # the engine's running fetch (third final fix wave F4).
            "endsFetch(",
            "fetchingEngines.remove(ObjectIdentifier(syncEngine))",
            "retry.append(.saveRecord(record.recordID))",
            "then:",
            # A delete that failed for a reason other than the record or zone being gone already is
            # tried again (Dart dropped it from its index when it asked for it).
            "sent.failedRecordDeletes",
            "retry.append(.deleteRecord(",
            "saveHeldZones(",
            "queueZones(neverKnown",
        ],
        # Fetched system fields are stored only after the batch reached the inbox. A refetch goes
        # the same way (fourth final fix wave F2).
        "handleFetched": ["deliverFetched("],
        "deliverFetched": ["then:", "store.outboxHolds("],
        # A private zone deleted in iCloud is held, never created again by the engine itself
        # (background runs included); only Dart turning sync on, or a reset, releases it.
        "handleRemovedZones": ["saveHeldZones(", "dropPending(inZones:"],
    },
    "PamnotSharePlugin.swift": {
        # A sheet closed as `cancelled` may still have sent an invitation link (copied, sent by
        # Messages): nothing `present` saved is taken back, and Dart is told to refresh whatever
        # the outcome.
        "present": ["signalShares()"],
    },
    "MeetingTranscription.swift": {
        # A route change (headphones, Bluetooth) restarts the microphone with the new input; only
        # when that fails does listening stop as interrupted.
        "restartAfterConfigurationChange": ["installTap()", "engine.start()", "interrupt()"],
    },
    "PamnotSyncBackground.swift": {
        # A push that is not from CloudKit is left alone.
        "handleRemoteNotification": ["return false"],
    },
}

# File name -> strings that must not appear (after comments are removed).
# Meeting audio is never written to a file, nothing goes over the network, and the old
# server-capable recognizer is not used.
MEETING_FORBIDDEN = ["AVAudioFile", "AVAudioRecorder", "URLSession", "SFSpeechRecognizer"]
FORBIDDEN = {
    "PamnotMeetingPlugin.swift": MEETING_FORBIDDEN,
    # `start` used to download the model and open the microphone in one step.
    "MeetingTranscription.swift": MEETING_FORBIDDEN + ["static func start("],
    # A known zone missing in iCloud is not created again from a send failure.
    "PamnotSyncEngineEvents.swift": ["queueZones(missingZones"],
    # Silent pushes need no permission; the user is never asked for notifications here.
    "PamnotSyncBackground.swift": ["requestAuthorization"],
    # No public link, no read-only public access, no address book access.
    # A cancelled sheet deletes no share and removes no participant (an invitation may be out).
    "PamnotSharePlugin.swift": [
        "CNContactStore", ".allowPublic", "publicPermission = .read",
        "discardCancelled", "removeParticipant(",
    ],
    "PamnotShareSupport.swift": ["CNContactStore", ".allowPublic", "publicPermission = .read"],
    # FlutterSceneDelegate does not implement the acceptance method: there is no super to call.
    "SceneDelegate.swift": ["super.windowScene("],
}

# Runner.entitlements: the iCloud container and CloudKit (design §5.4).
ENTITLEMENTS = RUNNER / "Runner.entitlements"
REQUIRED_ENTITLEMENTS = {
    "com.apple.developer.icloud-container-identifiers": ["iCloud.app.pamnot"],
    "com.apple.developer.icloud-services": ["CloudKit"],
    "aps-environment": "development",
}

APP_DELEGATE = RUNNER / "AppDelegate.swift"
# Calls didFinishLaunchingWithOptions must make before it returns (BGTaskScheduler requires the
# task to be registered before launch finishes).
APP_DELEGATE_LAUNCH_CALLS = (
    "PamnotSyncBackground.registerTasks()",
    "application.registerForRemoteNotifications()",
)

ERROR_CODES = {"bad_args", "unsupported", "no_account", "busy", "not_found", "failed"}

SWIFT_STRING = re.compile(r'"(?:[^"\\\n]|\\.)*"')
FORCE_UNWRAP = re.compile(r"[\w\)\]]!(?![=\w])")
BANNED_CALLS = ("print(", "NSLog(", "os_log(")
FLUTTER_ERROR_CODE = re.compile(r'FlutterError\(\s*code:\s*"((?:[^"\\]|\\.)*)"')
FLUTTER_ERROR_ANY = re.compile(r"FlutterError\(\s*code:")
ADOPTS_PLUGIN = re.compile(r"\b(?:class|extension)\s+\w+[^{]*:[^{]*\bFlutterPlugin\b")

DART_SENSITIVE = re.compile(r"title|body|text|payload|name", re.IGNORECASE)
DART_SIMPLE_INTERPOLATION = re.compile(r"\$([A-Za-z_]\w*)")
DART_BRACED_INTERPOLATION = re.compile(r"\$\{([^}]*)\}")

failures = []


def fail(message):
    failures.append(message)


def blank_strings(code):
    return SWIFT_STRING.sub('""', code)


def check_swift_file(name):
    path = RUNNER / name
    try:
        source = path.read_text(encoding="utf-8")
    except FileNotFoundError:
        fail(f"{name}: missing at {path.relative_to(ROOT)}")
        return
    except UnicodeDecodeError as error:
        fail(f"{name}: not UTF-8 ({error})")
        return

    code = strip_swift_comments(source)
    shape = blank_strings(code)

    if "try!" in shape:
        fail(f"{name}: try! must not be used")
    if "as!" in shape:
        fail(f"{name}: as! must not be used")
    for match in FORCE_UNWRAP.finditer(shape.replace("try!", "").replace("as!", "")):
        line = shape.count("\n", 0, match.start()) + 1
        fail(f"{name}:{line}: force unwrap must not be used")
    for call in BANNED_CALLS:
        if re.search(r"(?<![\w.])" + re.escape(call), shape):
            fail(f"{name}: {call} must not be used (no logging of user text)")
    if "publicCloudDatabase" in shape:
        fail(f"{name}: publicCloudDatabase must not be used")

    if ADOPTS_PLUGIN.search(shape) and "FlutterMethodNotImplemented" not in shape:
        fail(f"{name}: adopts FlutterPlugin but never returns FlutterMethodNotImplemented")

    coded = FLUTTER_ERROR_CODE.findall(code)
    if len(coded) != len(FLUTTER_ERROR_ANY.findall(code)):
        fail(f"{name}: every FlutterError(code:) must use a string literal code")
    for error_code in coded:
        if error_code not in ERROR_CODES:
            fail(f"{name}: FlutterError code {error_code!r} is not one of {sorted(ERROR_CODES)}")

    for needle in REQUIRED.get(name, ()):
        if needle not in code:
            fail(f"{name}: {needle!r} missing")
    check_function_bodies(name, code)
    for needle in FORBIDDEN.get(name, ()):
        if needle in code:
            fail(f"{name}: {needle!r} must not be used")


def function_body(code, name):
    match = re.search(r"\bfunc\s+" + re.escape(name) + r"\b[^{]*\{", code)
    if not match:
        return None
    depth, start = 1, match.end()
    for index in range(start, len(code)):
        if code[index] == "{":
            depth += 1
        elif code[index] == "}":
            depth -= 1
            if depth == 0:
                return code[start:index]
    return None


def check_function_bodies(name, code):
    for function, needles in REQUIRED_IN_FUNCTION.get(name, {}).items():
        body = function_body(code, function)
        if body is None:
            fail(f"{name}: func {function} missing")
            continue
        for needle in needles:
            if needle not in body:
                fail(f"{name}: func {function} must contain {needle!r}")


# Cases of PamnotSyncEngineEvents.handleEvent whose body must clear the engine's running fetch:
# a fetch cut short by an error or an account change ends no `didFetchChanges` (third final fix
# wave F4). Each is checked between its `case` and the next one.
FETCH_ENDING_CASES = (
    "case .accountChange(let change):",
    "case .didFetchRecordZoneChanges(let fetched):",
)
# Only errors that stop the engine's whole fetch end it (fourth final fix wave F4): no account,
# no sign-in, no network, no room. The engine retries a transient error itself, and one zone's
# error (a zone deleted, a record changed on the server) leaves the rest of the fetch running.
FETCH_ENDING_CODES = (
    ".notAuthenticated",
    ".accountTemporarilyUnavailable",
    ".networkUnavailable",
    ".quotaExceeded",
)
FETCH_GOING_ON_CODES = (
    ".zoneNotFound",
    ".userDeletedZone",
    ".serverRecordChanged",
    ".networkFailure",
    ".serviceUnavailable",
    ".requestRateLimited",
)


def check_fetch_ending():
    name = "PamnotSyncEngineEvents.swift"
    try:
        code = strip_swift_comments((RUNNER / name).read_text(encoding="utf-8"))
    except (FileNotFoundError, UnicodeDecodeError):
        return  # Reported by check_swift_file.
    body = function_body(code, "handleEvent") or ""
    for case in FETCH_ENDING_CASES:
        start = body.find(case)
        if start == -1:
            fail(f"{name}: handleEvent must handle {case!r}")
            continue
        end = body.find("case .", start + len(case))
        segment = body[start:end if end != -1 else len(body)]
        if "fetchingEngines.remove(ObjectIdentifier(syncEngine))" not in segment:
            fail(f"{name}: {case!r} must remove the engine from fetchingEngines")
    if "fetched.error" not in body or "endsFetch(" not in body:
        fail(f"{name}: a zone fetch error that ends the fetch must be checked with endsFetch(")
    helper = function_body(code, "endsFetch")
    if helper is None or "-> Bool" not in code[code.find("func endsFetch"):code.find("func endsFetch") + 80]:
        fail(f"{name}: func endsFetch(_ code: CKError.Code) -> Bool missing")
    else:
        for error_code in FETCH_ENDING_CODES:
            if error_code not in helper:
                fail(f"{name}: endsFetch must treat {error_code} as the end of a fetch")
        for error_code in FETCH_GOING_ON_CODES:
            if error_code in helper:
                fail(f"{name}: endsFetch must not treat {error_code} as the end of a fetch")
        if "default:" not in helper:
            fail(f"{name}: endsFetch must end its switch with default:")


def check_tables():
    for table_name, table in (
        ("REQUIRED", REQUIRED),
        ("REQUIRED_IN_FUNCTION", REQUIRED_IN_FUNCTION),
        ("FORBIDDEN", FORBIDDEN),
    ):
        for name in table:
            if name not in V3_SWIFT:
                fail(f"{table_name}: {name} is not listed in V3_SWIFT")


def check_entitlements():
    try:
        with ENTITLEMENTS.open("rb") as handle:
            entitlements = plistlib.load(handle)
    except FileNotFoundError:
        fail(f"{ENTITLEMENTS.relative_to(ROOT)}: missing")
        return
    except Exception as error:  # plistlib raises several types for a malformed file.
        fail(f"{ENTITLEMENTS.relative_to(ROOT)}: not a property list ({error})")
        return
    if not isinstance(entitlements, dict):
        fail(f"{ENTITLEMENTS.relative_to(ROOT)}: top level must be a dictionary")
        return
    for key, expected in REQUIRED_ENTITLEMENTS.items():
        if entitlements.get(key) != expected:
            fail(f"Runner.entitlements: {key} must be {expected}, found {entitlements.get(key)!r}")


def check_app_delegate():
    try:
        code = strip_swift_comments(APP_DELEGATE.read_text(encoding="utf-8"))
    except (FileNotFoundError, UnicodeDecodeError) as error:
        fail(f"AppDelegate.swift: unreadable ({error})")
        return
    body = function_body(code, "application")
    if body is None or "didFinishLaunchingWithOptions" not in code:
        fail("AppDelegate.swift: didFinishLaunchingWithOptions not found")
        return
    end = body.find("return super.application(")
    for call in APP_DELEGATE_LAUNCH_CALLS:
        at = body.find(call)
        if at == -1:
            fail(f"AppDelegate.swift: didFinishLaunchingWithOptions must call {call}")
        elif end != -1 and at > end:
            fail(f"AppDelegate.swift: {call} must come before didFinishLaunchingWithOptions returns")


def check_dart_logging():
    if not FEATURES.is_dir():
        return
    for path in sorted(FEATURES.rglob("*.dart")):
        try:
            lines = path.read_text(encoding="utf-8").splitlines()
        except UnicodeDecodeError as error:
            fail(f"{path.relative_to(ROOT)}: not UTF-8 ({error})")
            continue
        for number, line in enumerate(lines, start=1):
            if "debugPrint(" not in line:
                continue
            values = DART_SIMPLE_INTERPOLATION.findall(line) + DART_BRACED_INTERPOLATION.findall(line)
            if any(DART_SENSITIVE.search(value) for value in values):
                fail(f"{path.relative_to(ROOT)}:{number}: debugPrint must not interpolate user text")


def main():
    for name in V3_SWIFT:
        check_swift_file(name)
    check_tables()
    check_fetch_ending()
    check_entitlements()
    check_app_delegate()
    check_dart_logging()
    if failures:
        for message in failures:
            print(f"FAIL {message}")
        return 1
    print("v3 sources ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
