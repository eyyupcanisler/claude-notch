import AppKit
import ClaudeNotchCore
import SwiftUI
import XCTest

@testable import ClaudeNotch

/// The band's right side, drawn offscreen at the width it has beside a MacBook's notch (179 pt
/// notch in the 600 pt panel). A strip to its left stands for the camera housing: anything
/// drawn there is invisible on the real screen.
@MainActor
final class BandStatusTests: XCTestCase {
  private static let side: CGFloat = (600 - 179) / 2
  private static let housing: CGFloat = 120
  private static let height: CGFloat = 33
  private static let now = Date(timeIntervalSince1970: 1_800_000_000)

  /// Weekly only. From 80% to 94% its ring is amber.
  private static func claude(_ percent: Double) -> PlanUsage {
    PlanUsage(
      fiveHour: nil,
      sevenDay: PlanUsage.Window(percent: percent, resetsAt: now.addingTimeInterval(86_400)),
      readAt: now)
  }

  private static func agy(age: TimeInterval, weekly: Double = 20) -> AgyUsage {
    AgyUsage(
      pools: [AgyUsage.Pool(key: "gemini", label: "Gemini", fiveHour: 0, weekly: weekly)],
      readAt: now.addingTimeInterval(-age))
  }

  private static let freshAgy = agy(age: 60)
  private static let oldAgy = agy(age: 2 * 86_400)

  /// The side's own strip of the render, right of the housing.
  private static let right = housing..<(housing + side)

  private struct Case {
    var name: String
    var claude: Double = 91
    var agy: AgyUsage?
    var permissions: Int
    var working: Int
    /// There is room for agy's meter, so its label must be on screen; otherwise none of it.
    var showsAgy = false
  }

  private static let cases = [
    Case(name: "old agy, idle", agy: oldAgy, permissions: 0, working: 0, showsAgy: true),
    Case(name: "old agy, working", agy: oldAgy, permissions: 0, working: 1),
    Case(name: "old agy, permissions and working", agy: oldAgy, permissions: 2, working: 12),
    Case(name: "fresh agy, idle", agy: freshAgy, permissions: 0, working: 0, showsAgy: true),
    Case(name: "fresh agy, working", agy: freshAgy, permissions: 0, working: 1, showsAgy: true),
    Case(name: "fresh agy, permissions and working", agy: freshAgy, permissions: 2, working: 12),
    Case(name: "no agy, permissions and working", agy: nil, permissions: 2, working: 12),
  ]

  func testNothingIsDrawnUnderTheCameraHousing() throws {
    for c in Self.cases {
      let image = try render(c)
      XCTAssertEqual(
        image.count(x: 0..<Self.housing) { $0.alphaComponent > 0.1 }, 0, c.name)
    }
  }

  func testClaudeMeterStartsRightBesideTheHousing() throws {
    for c in Self.cases {
      let image = try render(c)
      // The amber ring, whole, in the first 20 pt right of the housing.
      XCTAssertGreaterThan(
        image.count(x: Self.housing..<(Self.housing + 20), where: Self.isAmber), 20, c.name)
    }
  }

  /// agy shows with its label (without it, its percentage reads as Claude's) or gives way. An
  /// old reading gives way before "N working" does.
  func testAgyMeterShowsWithItsLabelOrNotAtAll() throws {
    for c in Self.cases where c.agy != nil {
      let image = try render(c)
      let blue = image.count(x: Self.right, where: Self.isAgyBlue)
      if c.showsAgy {
        XCTAssertGreaterThan(blue, 10, c.name)
      } else {
        XCTAssertEqual(blue, 0, c.name)
      }
    }
  }

  func testPermissionsAndWorkingChipsSitAtTheFarEnd() throws {
    let farEnd = (Self.housing + Self.side / 2)..<(Self.housing + Self.side)
    for c in Self.cases where c.permissions > 0 {
      // The solid amber "N permissions" chip.
      XCTAssertGreaterThan(try render(c).count(x: farEnd, where: Self.isAmber), 200, c.name)
    }
    for c in Self.cases where c.permissions == 0 && c.working > 0 {
      XCTAssertGreaterThan(
        try render(c).count(x: farEnd) { $0.alphaComponent > 0.1 }, 200, c.name)
    }
  }

  /// Both at 100% with an old agy reading is the widest pair of meters. It fits only if no
  /// gap is kept for chips that are not there.
  func testWidestMetersStillFitWithNoChips() throws {
    let c = Case(
      name: "both at 100%, old, idle", claude: 100, agy: Self.agy(age: 59 * 60, weekly: 100),
      permissions: 0, working: 0)
    let image = try render(c)
    XCTAssertGreaterThan(image.count(x: Self.right, where: Self.isAgyBlue), 10, c.name)
    XCTAssertEqual(image.count(x: 0..<Self.housing) { $0.alphaComponent > 0.1 }, 0, c.name)
  }

  // MARK: Rendering

  private static func isAmber(_ c: NSColor) -> Bool {
    c.alphaComponent > 0.3 && c.redComponent > 0.7 && c.greenComponent > 0.45
      && c.blueComponent < 0.45
  }

  /// The "agy" label's blue (0x8AB4F8), full or dimmed.
  private static func isAgyBlue(_ c: NSColor) -> Bool {
    c.alphaComponent > 0.2 && c.blueComponent > c.redComponent * 1.4
      && c.blueComponent > c.greenComponent * 1.15
  }

  private struct Image {
    let rep: NSBitmapImageRep
    let scale: CGFloat

    func count(x: Range<CGFloat>, where matches: (NSColor) -> Bool) -> Int {
      var n = 0
      for px in Int(x.lowerBound * scale)..<min(Int(x.upperBound * scale), rep.pixelsWide) {
        for py in 0..<rep.pixelsHigh {
          if let color = rep.colorAt(x: px, y: py), matches(color) { n += 1 }
        }
      }
      return n
    }
  }

  private func render(_ c: Case) throws -> Image {
    _ = NSApplication.shared
    let width = Self.housing + Self.side
    let view = HStack(spacing: 0) {
      Color.clear.frame(width: Self.housing)
      BandStatus(
        claude: Self.claude(c.claude), agy: c.agy, permissions: c.permissions,
        working: c.working, now: Self.now, showCards: {}
      )
      .frame(width: Self.side, alignment: .trailing)
    }
    .frame(width: width, height: Self.height)
    let host = NSHostingView(rootView: view)
    host.frame = CGRect(x: 0, y: 0, width: width, height: Self.height)
    let window = NSWindow(
      contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: rep)
    return Image(rep: rep, scale: CGFloat(rep.pixelsWide) / width)
  }
}
