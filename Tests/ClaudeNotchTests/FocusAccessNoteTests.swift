import AppKit
import SwiftUI
import XCTest

@testable import ClaudeNotch

/// The note in Settings → Notifications while the app cannot read the macOS Focus state: its
/// URL must be the Full Disk Access pane (the access macOS asks for before an app may read
/// ~/Library/DoNotDisturb), and its lines must wrap instead of asking for more width.
@MainActor
final class FocusAccessNoteTests: XCTestCase {
  func testTheURLIsTheFullDiskAccessPane() throws {
    XCTAssertEqual(
      FocusAccessNote.settingsURL,
      "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
    XCTAssertNotNil(URL(string: FocusAccessNote.settingsURL))
  }

  /// The note's height at `width`, laid out as a Form row lays it out: the width is fixed, the
  /// height is what the note asks for.
  private func height(at width: CGFloat) -> CGFloat {
    _ = NSApplication.shared
    let host = NSHostingView(rootView: FocusAccessNote().frame(width: width, alignment: .leading))
    host.frame = CGRect(x: 0, y: 0, width: width, height: 600)
    let window = NSWindow(
      contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    host.layoutSubtreeIfNeeded()
    return host.fittingSize.height
  }

  /// In a Settings row (narrower than the 480 pt window) the two captions wrap onto more lines,
  /// so the note grows taller than where each caption fits on one line.
  func testTheNoteWrapsInANarrowRow() {
    let oneLineEach = height(at: 2000)
    XCTAssertGreaterThan(oneLineEach, 0)
    XCTAssertGreaterThan(height(at: 360), oneLineEach + 10)
  }
}
