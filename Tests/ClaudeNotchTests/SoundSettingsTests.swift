import AppKit
import ClaudeNotchCore
import SwiftUI
import XCTest

@testable import ClaudeNotch

/// Claude's sounds in Quick settings: one switch for all four, a tick for each.
@MainActor
final class SoundSettingsTests: XCTestCase {
  private var suite = ""
  private var defaults: UserDefaults!

  override func setUp() async throws {
    suite = "claudenotch.tests.sound.\(UUID().uuidString)"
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

  private func stored(_ e: SoundEvent) -> Bool? {
    defaults.object(forKey: "sound.\(e.rawValue)") as? Bool
  }

  func testAFreshInstallHasEverySoundOn() {
    let settings = NotchSettings(defaults: defaults)
    XCTAssertTrue(settings.claudeSounds)
    XCTAssertTrue(SoundEvent.allCases.allSatisfy { settings.soundEnabled($0) })
  }

  /// The state that hid the sounds on the user's Mac: all four off, which the switch shows.
  func testAllFourOffShowsTheSwitchOffAndOneClickTurnsAllOn() {
    for e in SoundEvent.allCases { defaults.set(false, forKey: "sound.\(e.rawValue)") }
    let settings = NotchSettings(defaults: defaults)
    XCTAssertFalse(settings.claudeSounds)

    settings.claudeSounds = true

    XCTAssertTrue(SoundEvent.allCases.allSatisfy { settings.soundEnabled($0) })
    XCTAssertEqual(SoundEvent.allCases.map(stored), [true, true, true, true])
    // Saved: a restart keeps them on.
    XCTAssertTrue(NotchSettings(defaults: defaults).claudeSounds)
  }

  /// The mixed state: 2 of 4 on shows the switch on; off turns all four off; on again turns
  /// all four on (the earlier mix is not kept).
  func testAMixShowsOnAndTheSwitchSetsAllFour() {
    let settings = NotchSettings(defaults: defaults)
    settings.setSound(.done, false)
    settings.setSound(.error, false)
    XCTAssertTrue(settings.claudeSounds)

    settings.claudeSounds = false
    XCTAssertEqual(SoundEvent.allCases.map(stored), [false, false, false, false])
    XCTAssertFalse(settings.claudeSounds)

    settings.claudeSounds = true
    XCTAssertEqual(SoundEvent.allCases.map(stored), [true, true, true, true])
  }

  /// One tick back on turns the switch back on.
  func testOneTickTurnsTheSwitchOn() {
    let settings = NotchSettings(defaults: defaults)
    settings.claudeSounds = false
    settings.setSound(.question, true)
    XCTAssertTrue(settings.claudeSounds)
  }

  /// The four ticks fit on one line in a Quick settings card of the 600 pt panel: 600 minus
  /// the page's 10 pt sides, two columns 10 pt apart, minus the card's 10 pt sides = 265 pt.
  func testTheFourTicksFitOnOneLineAtThePanelsWidth() throws {
    _ = NSApplication.shared
    let width: CGFloat = (600 - 2 * QuickSettingsView.padding - QuickSettingsView.columnSpacing)
      / 2 - 2 * 10
    XCTAssertEqual(width, 265)
    let settings = NotchSettings(defaults: defaults)
    let host = NSHostingView(rootView: SoundTicks(settings: settings).frame(width: width))
    host.frame = CGRect(x: 0, y: 0, width: width, height: 200)
    let window = NSWindow(
      contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    host.layoutSubtreeIfNeeded()
    // One line of ticks is 22 pt high; two lines (the fallback) would be 44.
    XCTAssertEqual(host.fittingSize.height, 22, accuracy: 0.5)
  }
}
