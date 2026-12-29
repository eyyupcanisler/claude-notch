import XCTest

@testable import ClaudeNotch

@MainActor
final class DisplayModeSettingsTests: XCTestCase {
  private var suite = ""
  private var defaults: UserDefaults!

  override func setUp() async throws {
    suite = "claudenotch.tests.display.\(UUID().uuidString)"
    defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
  }

  override func tearDown() async throws {
    defaults.removePersistentDomain(forName: suite)
    CFPreferencesAppSynchronize(suite as CFString)
    try? FileManager.default.removeItem(
      at: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Preferences/\(suite).plist"))
  }

  func testAnExternalScreenGetsNoPillUnlessTheUserChoseOne() {
    XCTAssertEqual(NotchSettings(defaults: defaults).displayMode, .notchOnly)
  }

  func testAChosenScreenModeIsKept() {
    for mode in DisplayMode.allCases {
      NotchSettings(defaults: defaults).displayMode = mode
      XCTAssertEqual(NotchSettings(defaults: defaults).displayMode, mode)
    }
  }
}
