import AppKit
import ClaudeNotchCore
import XCTest

@testable import ClaudeNotch

/// Normal / Quiet / Meeting in the settings: the old silent mode carries over, the choices are
/// saved, and a Focus or a call makes the mode stronger without changing the user's choice.
@MainActor
final class AlertModeSettingsTests: XCTestCase {
  private var suite = ""
  private var defaults: UserDefaults!

  override func setUp() async throws {
    suite = "claudenotch.tests.mode.\(UUID().uuidString)"
    defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
  }

  /// Empties the suite and deletes its plist (`removePersistentDomain` alone leaves an empty
  /// file in ~/Library/Preferences for every run).
  override func tearDown() async throws {
    defaults.removePersistentDomain(forName: suite)
    CFPreferencesAppSynchronize(suite as CFString)
    try? FileManager.default.removeItem(
      at: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Preferences/\(suite).plist"))
  }

  func testAFreshInstallIsNormalWithDetectionOnAndDoNotDisturbMeaningQuiet() {
    let settings = NotchSettings(defaults: defaults)
    XCTAssertEqual(settings.alertMode, .normal)
    XCTAssertEqual(settings.dndMeans, .quiet)
    XCTAssertTrue(settings.detectCalls)
    XCTAssertEqual(settings.mode, .normal)
  }

  /// An install that had silent mode on starts in Quiet; off stays Normal.
  func testSilentModeOnBecomesQuiet() {
    defaults.set(true, forKey: "silentMode")
    XCTAssertEqual(NotchSettings(defaults: defaults).alertMode, .quiet)
    defaults.set(false, forKey: "silentMode")
    XCTAssertEqual(NotchSettings(defaults: defaults).alertMode, .normal)
  }

  /// Once a mode is saved, the old switch no longer counts.
  func testTheSavedModeWinsOverTheOldSwitch() {
    defaults.set(true, forKey: "silentMode")
    let settings = NotchSettings(defaults: defaults)
    settings.alertMode = .meeting
    XCTAssertEqual(defaults.string(forKey: AlertMode.defaultsKey), "meeting")
    XCTAssertEqual(NotchSettings(defaults: defaults).alertMode, .meeting)
  }

  func testTheAutomaticChoicesAreSaved() {
    let settings = NotchSettings(defaults: defaults)
    settings.dndMeans = .meeting
    settings.detectCalls = false
    let again = NotchSettings(defaults: defaults)
    XCTAssertEqual(again.dndMeans, .meeting)
    XCTAssertFalse(again.detectCalls)
  }

  /// A Focus and a call raise the mode; the user's own choice stays as it was, so the mode
  /// goes back to it when they end.
  func testAFocusOrACallRaisesTheModeAndLeavesTheChoice() {
    let settings = NotchSettings(defaults: defaults)
    settings.focusActive = true
    XCTAssertEqual(settings.alertState, AlertState(mode: .quiet, reason: .focus, floor: .quiet))
    settings.dndMeans = .meeting
    XCTAssertEqual(settings.mode, .meeting)
    settings.focusActive = false
    XCTAssertEqual(settings.mode, .normal)

    settings.micInUse = true
    XCTAssertEqual(settings.alertState, AlertState(mode: .quiet, reason: .microphone, floor: .quiet))
    settings.cameraInUse = true
    XCTAssertEqual(settings.alertState.reason, .camera)
    XCTAssertEqual(settings.mode, .meeting)
    settings.detectCalls = false
    XCTAssertEqual(settings.mode, .normal, "detection off: the call no longer counts")
    XCTAssertEqual(settings.alertMode, .normal)
  }

  /// During a call the picker shows the call's Quiet: clicking it changes nothing (Normal comes
  /// back after the call); clicking Meeting makes Meeting the user's own choice.
  func testClickingTheModeInEffectChangesNothing() {
    let settings = NotchSettings(defaults: defaults)
    settings.micInUse = true
    settings.pickMode(.quiet)
    XCTAssertEqual(settings.alertMode, .normal)
    XCTAssertNil(defaults.object(forKey: AlertMode.defaultsKey))
    settings.pickMode(.meeting)
    XCTAssertEqual(settings.alertMode, .meeting)
    settings.micInUse = false
    XCTAssertEqual(settings.mode, .meeting)
  }

  /// The line under the picker names the reason, then the mode (compared through `loc`, so
  /// the test holds in either UI language).
  func testTheLineSaysWhy() {
    let settings = NotchSettings(defaults: defaults)
    settings.quietHours = false
    XCTAssertEqual(
      AlertModeText.line(settings),
      loc("Everything shows beside the notch and plays your ticked sounds."))
    settings.cameraInUse = true
    XCTAssertEqual(
      AlertModeText.line(settings), loc("The camera is in use: Meeting until it ends."))
    settings.cameraInUse = false
    settings.focusActive = true
    XCTAssertEqual(AlertModeText.line(settings), loc("Do Not Disturb is on: Quiet until it ends."))
  }
}
