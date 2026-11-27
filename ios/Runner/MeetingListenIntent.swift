import AppIntents

/// "Toplantıyı Dinle": opens Pamnot on the meeting screen and starts listening. Shown in Shortcuts,
/// Spotlight, Siri and the Action button without any setup. Needs no entitlement. Below iOS 26
/// Dart opens the meeting screen, which says that iOS 26 is needed.
struct MeetingListenIntent: AppIntent {
  static let title: LocalizedStringResource = "Listen to Meeting"
  static let description = IntentDescription("Opens Pamnot and starts turning the meeting into text.")

  @MainActor
  func perform() async throws -> some IntentResult {
    PamnotLaunchBridge.shared.request("meeting")
    return .result()
  }
}

// openAppWhenRun is deprecated in the iOS 26 SDK (supportedModes replaces it, iOS 26+ only).
// Apple's documented way to keep supporting older iOS versions without the warning.
@available(*, deprecated)
extension MeetingListenIntent {
  static var openAppWhenRun: Bool { true }
}
