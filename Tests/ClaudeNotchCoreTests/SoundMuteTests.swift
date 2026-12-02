import ClaudeNotchCore
import XCTest

/// The grey line under Quick settings' Sound card: what mutes the sounds right now.
final class SoundMuteTests: XCTestCase {
  func testNothingMutesWithoutQuietHoursOrFocus() {
    XCTAssertNil(SoundMute.now(quietNow: false, quietEnd: 8, focusOn: false))
  }

  func testQuietHoursSayWhenTheyEnd() {
    XCTAssertEqual(
      SoundMute.now(quietNow: true, quietEnd: 8, focusOn: false), .quietHours(untilHour: 8))
  }

  func testAFocusMutesAllButWhatBlocksClaude() {
    XCTAssertEqual(SoundMute.now(quietNow: false, quietEnd: 8, focusOn: true), .focus)
  }

  /// Quiet hours mute every sound, a Focus only some: the stronger one is named.
  func testQuietHoursWinOverAFocus() {
    XCTAssertEqual(
      SoundMute.now(quietNow: true, quietEnd: 7, focusOn: true), .quietHours(untilHour: 7))
  }
}
