import AppKit
import SwiftUI
import XCTest

@testable import ClaudeNotch

/// Quick settings is one page with no scrolling while it fits under the band. When it does not
/// fit (several warnings under the module switches at once, with the Sound card's lines), it
/// scrolls inside the room left instead of being cut off, so the footer's All settings… stays
/// reachable (`View.scrollsPast`).
@MainActor
final class QuickSettingsLayoutTests: XCTestCase {
  /// The height the panel's body gets for `content`, as in the panel: its ideal height
  /// (`fixedSize` vertically, as `NotchView` lays out its body).
  private func height(of content: some View, limit: CGFloat) -> CGFloat {
    _ = NSApplication.shared
    let view = content.scrollsPast(limit)
      .frame(width: 580)
      .fixedSize(horizontal: false, vertical: true)
    let host = NSHostingView(rootView: view)
    host.frame = CGRect(x: 0, y: 0, width: 580, height: 900)
    let window = NSWindow(
      contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    host.layoutSubtreeIfNeeded()
    return host.fittingSize.height
  }

  func testAPageThatFitsKeepsItsOwnHeight() {
    XCTAssertEqual(height(of: Color.red.frame(height: 300), limit: 527), 300, accuracy: 0.5)
  }

  func testATallerPageStopsAtTheRoomLeftAndScrolls() {
    XCTAssertEqual(height(of: Color.red.frame(height: 800), limit: 527), 527, accuracy: 0.5)
  }
}
