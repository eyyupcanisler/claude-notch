import ClaudeNotchCore
import XCTest

/// Dictation is not a call (`DictationApps`): what the user's Mac reported on 2026-12-02.
final class DictationAppsTests: XCTestCase {
  func testSuperwhisperIsDictation() {
    XCTAssertTrue(
      DictationApps.isDictation(
        bundleID: "com.superduper.superwhisper",
        program: "/Applications/superwhisper.app/Contents/MacOS/superwhisper"))
  }

  /// Claude Code's program file is named after its version: only the bundle ID tells.
  func testClaudeCodeVoiceInputIsDictation() {
    XCTAssertTrue(
      DictationApps.isDictation(
        bundleID: "com.anthropic.claude-code",
        program: "/Users/u/.local/share/claude/versions/2.1.334"))
  }

  /// agy reports no bundle ID: its program name tells.
  func testAgyVoiceInputIsDictation() {
    XCTAssertTrue(
      DictationApps.isDictation(
        bundleID: "", program: "/Users/u/.local/bin/agy"))
  }

  func testAHelperOfAListedAppIsDictationAndCaseDoesNotMatter() {
    XCTAssertTrue(
      DictationApps.isDictation(bundleID: "com.electron.wispr-flow.helper", program: nil))
    XCTAssertTrue(DictationApps.isDictation(bundleID: nil, program: "/x/SuperWhisper"))
  }

  /// Call apps, and look-alike IDs, still count as a call.
  func testCallAppsAreNotDictation() {
    for id in ["us.zoom.xos", "com.microsoft.teams2", "com.apple.FaceTime", "com.google.Chrome",
      "com.anthropic.claude-codex", "com.superduper"]
    {
      XCTAssertFalse(DictationApps.isDictation(bundleID: id, program: "/Applications/x"), id)
    }
    XCTAssertFalse(DictationApps.isDictation(bundleID: nil, program: nil))
    XCTAssertFalse(DictationApps.isDictation(bundleID: nil, program: "/usr/bin/agyx"))
  }

  /// Only the app's own program counts: a browser that agy started and that joins a call is
  /// still a call (its own ID and program are the browser's).
  func testABrowserStartedFromAgyIsStillACall() {
    XCTAssertFalse(
      DictationApps.isDictation(
        bundleID: "com.google.Chrome.helper",
        program: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Helper"))
  }
}
