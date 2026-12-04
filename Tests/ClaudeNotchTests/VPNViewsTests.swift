import AppKit
import ClaudeNotchCore
import SwiftUI
import XCTest

@testable import ClaudeNotch

/// The VPN padlock ("Latch"): its one-shots are pure functions of time, sampled here at the
/// design's key moments, and its poses drawn offscreen to check the colours.
///
/// Set `VPN_LOOK_DIR` to a folder to also save the renders as PNGs there (the still poses, the
/// ear on a strip of menu bar, and a filmstrip of each moment every 40 ms), to look at them
/// without running the app: `VPN_LOOK_DIR=/tmp/vpn-look swift test --filter VPNViewsTests`.
@MainActor
final class VPNViewsTests: XCTestCase {
  private let accuracy = 0.02

  // MARK: Timelines

  func testClickLinesUpDropsShutAndSeals() {
    let (t, loop) = LockMoves.moment(
      .connected, from: .open, entering: false, looping: false, slump: true, ring: true)
    XCTAssertNil(loop)
    XCTAssertEqual(t.duration, 0.662, accuracy: 0.001)
    XCTAssertEqual(t.pose(at: 0), .open, "it starts from the lock on screen")
    // Line-up (0 to 160 ms): straight over the holes, lifted a little more (the wind-up).
    let lined = t.pose(at: 0.16)
    XCTAssertEqual(lined.swing, 0, accuracy: accuracy)
    XCTAssertEqual(lined.lift, 3.8, accuracy: accuracy)
    // The drop crosses the latch at 242 ms and overshoots 0.48 pt into the body at 280 ms.
    XCTAssertEqual(t.pose(at: 0.242).lift, 0, accuracy: 0.05)
    XCTAssertEqual(t.pose(at: 0.28).lift, -0.48, accuracy: accuracy)
    // The squash peaks 40 ms after the impact, about the body's bottom centre.
    let squash = t.pose(at: 0.282)
    XCTAssertEqual(squash.scaleX, 1.08, accuracy: accuracy)
    XCTAssertEqual(squash.scaleY, 0.86, accuracy: accuracy)
    // The seal: no jade before the impact, all jade 120 ms after it.
    XCTAssertEqual(t.pose(at: 0.24).jade, 0, accuracy: accuracy)
    XCTAssertEqual(t.pose(at: 0.362).jade, 1, accuracy: accuracy)
    // The ring spreads from the impact and is gone at the end.
    XCTAssertGreaterThan(t.pose(at: 0.3).ring, 0)
    XCTAssertLessThan(t.pose(at: 0.3).ring, 1)
    assertPose(t.end, .closed, "it ends as the steady lock")
  }

  func testClickAfterTheEarAppearsWaitsForTheLockToFadeIn() {
    let (t, _) = LockMoves.moment(
      .connected, from: .closed, entering: true, looping: false, slump: true, ring: true)
    XCTAssertEqual(t.duration, 0.18 + 0.662, accuracy: 0.001)
    let first = t.pose(at: 0)
    XCTAssertEqual(first.opacity, 0)
    XCTAssertEqual(first.scaleX, 0.9)
    XCTAssertEqual(first.lift, 3, "it appears open and hollow, whatever comes next")
    XCTAssertEqual(t.pose(at: 0.2).opacity, 1, accuracy: accuracy)
    assertPose(t.end, .closed)
  }

  func testSealBreaksPopsOpenAndSlumps() {
    let (t, _) = LockMoves.moment(
      .dropped, from: .closed, entering: false, looping: false, slump: true, ring: true)
    XCTAssertEqual(t.duration, 0.76, accuracy: 0.001)
    // The push down before the release.
    XCTAssertEqual(t.pose(at: 0.06).lift, -0.4, accuracy: accuracy)
    XCTAssertEqual(t.pose(at: 0.06).swing, 0, accuracy: accuracy)
    // The pop overshoots past open, then settles at 360 ms.
    XCTAssertLessThan(t.pose(at: 0.22).swing, -19)
    XCTAssertGreaterThan(t.pose(at: 0.22).lift, 3.2)
    XCTAssertEqual(t.pose(at: 0.36).lift, 3, accuracy: accuracy)
    XCTAssertEqual(t.pose(at: 0.36).swing, -18, accuracy: accuracy)
    // The jade drains (60 to 260 ms); no red at any time.
    XCTAssertEqual(t.pose(at: 0.26).jade, 0, accuracy: accuracy)
    for ms in stride(from: 0, through: 760, by: 20) {
      XCTAssertEqual(t.pose(at: Double(ms) / 1000).alert, 0, "\(ms) ms")
    }
    assertPose(t.end, .slumped)
  }

  func testClaspOnlyOpensOnADrop() {
    let (t, _) = LockMoves.moment(
      .dropped, from: .closed, entering: false, looping: false, slump: false, ring: false)
    XCTAssertEqual(t.duration, 0.36, accuracy: 0.001)
    assertPose(t.end, .open)
  }

  func testRejectTurnsRedAndShakesLikeAWrongPassword() {
    let (t, _) = LockMoves.moment(
      .failed(reason: "login rejected"), from: .open, entering: false, looping: false,
      slump: true, ring: true)
    XCTAssertEqual(t.duration, 0.58, accuracy: 0.001)
    XCTAssertEqual(t.pose(at: 0.12).alert, 1, accuracy: accuracy)
    let shake: [(ms: Double, x: Double)] = [
      (60, 0), (120, -2.5), (190, 2.5), (260, -2), (330, 2), (400, -1.2), (470, 1.2), (580, 0),
    ]
    for key in shake {
      XCTAssertEqual(t.pose(at: key.ms / 1000).shakeX, key.x, accuracy: accuracy, "\(key.ms) ms")
    }
    // It stays inside the ear's 6 pt margins.
    for ms in stride(from: 0, through: 580, by: 5) {
      XCTAssertLessThanOrEqual(abs(t.pose(at: Double(ms) / 1000).shakeX), 2.5 + 1e-9)
    }
    assertPose(t.end, .alert)
  }

  func testRejectFromAShutLockBreaksTheSealFirst() {
    let (t, _) = LockMoves.moment(
      .failed(reason: nil), from: .closed, entering: false, looping: false, slump: true,
      ring: true)
    XCTAssertEqual(t.duration, 0.36 + 0.58, accuracy: 0.001)
    XCTAssertEqual(t.pose(at: 0.36).jade, 0, accuracy: accuracy)
    XCTAssertEqual(t.pose(at: 0.36).alert, 0, accuracy: accuracy, "red only after the seal broke")
    assertPose(t.end, .alert)
  }

  func testConnectingLoopTriesTheLatchEvery2_4Seconds() {
    let loop = LockMoves.loop(from: .open)
    XCTAssertEqual(loop.duration, 2.4, accuracy: 0.001)
    XCTAssertEqual(loop.pose(at: 0.24).swing, -9, accuracy: accuracy)
    XCTAssertEqual(loop.pose(at: 0.24).lift, 2.2, accuracy: accuracy)
    // Back by 640 ms, then still until the next cycle; only the shackle ever moves.
    for ms in stride(from: 640, through: 2400, by: 40) {
      assertPose(loop.pose(at: Double(ms) / 1000), .open, "\(ms) ms")
    }
    for ms in stride(from: 0, through: 2400, by: 20) {
      var p = loop.pose(at: Double(ms) / 1000)
      p.lift = LockPose.open.lift
      p.swing = LockPose.open.swing
      assertPose(p, .open, "\(ms) ms")
    }
  }

  func testConnectingEarFadesInThenLoops() {
    let (t, loop) = LockMoves.moment(
      .connecting, from: .open, entering: true, looping: true, slump: true, ring: true)
    XCTAssertEqual(t.duration, 0.4, accuracy: 0.001, "the loop starts 400 ms after the lock")
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let motion = LockMotion(id: 1, start: start, kind: .timeline(t, loop: loop))
    XCTAssertNil(motion.duration, "a loop runs until replaced")
    XCTAssertEqual(motion.pose(at: start).opacity, 0)
    assertPose(motion.pose(at: start + 0.4), .open)
    XCTAssertEqual(motion.pose(at: start + 0.4 + 0.24).swing, -9, accuracy: accuracy)
    XCTAssertEqual(motion.pose(at: start + 0.4 + 2.4 + 0.24).swing, -9, accuracy: accuracy)
    // The panel's clasp never loops.
    let clasp = LockMoves.moment(
      .connecting, from: .closed, entering: false, looping: false, slump: false, ring: false)
    XCTAssertNil(clasp.loop)
    assertPose(clasp.timeline.end, .open, "from a shut lock the seal breaks first")
  }

  func testAMomentLandingMidWayStartsFromThePoseOnScreen() {
    let (shake, _) = LockMoves.moment(
      .failed(reason: nil), from: .open, entering: false, looping: false, slump: true,
      ring: true)
    let mid = shake.pose(at: 0.19)
    for moment in [VPNMoment.connecting, .connected, .dropped, .failed(reason: nil)] {
      let (t, _) = LockMoves.moment(
        moment, from: mid, entering: false, looping: true, slump: true, ring: true)
      XCTAssertEqual(t.pose(at: 0), mid, "\(moment)")
    }
    // A click caught mid-ring: the ring vanishes at once instead of shrinking back.
    let (click, _) = LockMoves.moment(
      .connected, from: .open, entering: false, looping: false, slump: true, ring: true)
    let ringing = click.pose(at: 0.4)
    XCTAssertGreaterThan(ringing.ring, 0)
    let (drop, _) = LockMoves.moment(
      .dropped, from: ringing, entering: false, looping: false, slump: true, ring: true)
    XCTAssertEqual(drop.pose(at: 0.001).ring, 0)
  }

  /// The loop's tip moves for 0.64 s of each 2.4 s cycle; its frames pause for the rest.
  func testTheLoopRestsBetweenTips() {
    let loop = LockMoves.loop(from: .open)
    XCTAssertEqual(loop.moving, 0.64, accuracy: 0.001)
    XCTAssertEqual(loop.duration, LockMoves.loopPeriod)
    let lead = 0.4
    XCTAssertNil(LockMoves.loopRest(at: 0.2, lead: lead, moving: 0.64), "before the loop")
    XCTAssertNil(LockMoves.loopRest(at: lead + 0.3, lead: lead, moving: 0.64), "the tip moves")
    XCTAssertEqual(
      LockMoves.loopRest(at: lead + 1, lead: lead, moving: 0.64) ?? -1, 1.4, accuracy: 0.001)
    XCTAssertNil(LockMoves.loopRest(at: lead + 2.4 + 0.1, lead: lead, moving: 0.64), "next tip")
    XCTAssertEqual(
      LockMoves.untilLoopRest(at: lead + 0.3, lead: lead, moving: 0.64), 0.39, accuracy: 0.001)
    XCTAssertEqual(LockMoves.untilLoopRest(at: 0, lead: lead, moving: 0.64), 1.09, accuracy: 0.001)
    // The pose while it rests is the still open lock: pausing there shows the right frame.
    let rest = loop.pose(at: 0.64 + LockMoves.restSlack)
    XCTAssertEqual(rest.swing, LockPose.open.swing, accuracy: accuracy)
    XCTAssertEqual(rest.lift, LockPose.open.lift, accuracy: accuracy)
  }

  /// The lock's ear never tucks (a tucked ear cut the lock in half at the camera housing, seen
  /// on a real screen): it is always wide enough for the whole lock with a margin each side.
  func testTheEarAlwaysHoldsTheWholeLock() {
    XCTAssertEqual(VPNLockEar.width, 22)
    XCTAssertGreaterThanOrEqual(VPNLockEar.width - LockGeometry.width, 2 * 5)
  }

  /// A VPN wing note leads with the 10 pt lock, not the 6 pt dot: the wing is measured with it,
  /// so the title is not cut ("VPN didn't conne…").
  func testAVPNNoteIsMeasuredWithItsLock() throws {
    let vpn = WingText.module(try XCTUnwrap(VPNMoment.failed(reason: nil).note(at: Date())))
    XCTAssertEqual(vpn.lead, LockGeometry.width)
    XCTAssertEqual(
      vpn.contentWidths.left,
      WingText.measure(vpn.left, WingText.leftFont) + LockGeometry.width + WingText.gap)
    let other = WingText.module(
      ModuleNote(source: .battery, id: "b", title: "Charging", validUntil: Date()))
    XCTAssertEqual(other.lead, WingText.dot)
    XCTAssertEqual(
      other.contentWidths.left,
      WingText.measure(other.left, WingText.leftFont) + WingText.dot + WingText.gap)
  }

  func testLooksAndTonesPickTheirPoses() {
    XCTAssertEqual(VPNEarLook.locked.pose, .closed)
    XCTAssertEqual(VPNEarLook.connecting(looping: true).pose, .open)
    XCTAssertTrue(VPNEarLook.connecting(looping: true).loops)
    XCTAssertFalse(VPNEarLook.connecting(looping: false).loops)
    XCTAssertEqual(VPNEarLook.dropped.pose, .slumped)
    XCTAssertEqual(VPNEarLook.alert.pose, .alert)
    XCTAssertEqual(VPNFooter.Tone.connected.claspPose, .closed)
    XCTAssertEqual(VPNFooter.Tone.connecting.claspPose, .open)
    XCTAssertEqual(VPNFooter.Tone.dropped.claspPose, .open)
    XCTAssertEqual(VPNFooter.Tone.failed.claspPose, .alert)
  }

  private func assertPose(
    _ a: LockPose, _ b: LockPose, _ message: String = "", file: StaticString = #filePath,
    line: UInt = #line
  ) {
    for field in LockPose.fields {
      XCTAssertEqual(
        a[keyPath: field], b[keyPath: field], accuracy: 1e-6, "\(field) \(message)", file: file,
        line: line)
    }
  }

  // MARK: Drawing

  func testClosedLockIsJadeWithNoRed() throws {
    let image = try render(PadlockGlyph(pose: .closed), theme: .classic)
    XCTAssertGreaterThan(image.count(where: Self.isJade), 20)
    XCTAssertEqual(image.count(where: Self.isClassicRed), 0)
  }

  func testOpenLockIsAWhiteOutlineWithNoJade() throws {
    let image = try render(PadlockGlyph(pose: .open), theme: .classic)
    XCTAssertEqual(image.count(where: Self.isJade), 0)
    XCTAssertGreaterThan(image.count(where: Self.isGreyInk), 10)
  }

  func testAlertLockUsesThePalettesErrorColour() throws {
    let classic = try render(PadlockGlyph(pose: .alert), theme: .classic)
    XCTAssertGreaterThan(classic.count(where: Self.isClassicRed), 20)
    XCTAssertEqual(classic.count(where: Self.isJade), 0)
    let colorblind = try render(PadlockGlyph(pose: .alert), theme: .colorblind)
    XCTAssertGreaterThan(colorblind.count(where: Self.isColorblindRed), 20)
    XCTAssertEqual(colorblind.count(where: Self.isClassicRed), 0)
  }

  /// The ear: black from its part under the notch to its rounded outer end, the lock only in
  /// the visible 22 pt.
  func testEarDrawsTheLockInItsVisiblePart() throws {
    let ear = VPNLockEar(look: .locked, shot: nil, height: 32, label: "VPN connected")
    let image = try render(ear, theme: .classic)
    let overlap = Int(SpotifyEars.overlap * image.scale)
    XCTAssertEqual(image.count(x: 0..<overlap, where: Self.isJade), 0)
    XCTAssertGreaterThan(image.count(x: overlap..<image.rep.pixelsWide, where: Self.isJade), 20)
    // The black reaches the top-left corner (fused to its neighbour) and the outer-bottom
    // corner is rounded (see-through).
    XCTAssertTrue(Self.isBlack(try XCTUnwrap(image.rep.colorAt(x: 1, y: 1))))
    let corner = try XCTUnwrap(
      image.rep.colorAt(x: image.rep.pixelsWide - 1, y: image.rep.pixelsHigh - 1))
    XCTAssertLessThan(corner.alphaComponent, 0.1)
  }

  /// Not a check: saves the looks as PNGs when `VPN_LOOK_DIR` is set.
  func testSaveLooksWhenAsked() throws {
    guard let dir = ProcessInfo.processInfo.environment["VPN_LOOK_DIR"], !dir.isEmpty else {
      throw XCTSkip("set VPN_LOOK_DIR to save the renders")
    }
    let folder = URL(fileURLWithPath: dir, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for (name, pose) in [
      ("closed", LockPose.closed), ("open", .open), ("slumped", .slumped), ("alert", .alert),
    ] {
      try save(PadlockGlyph(pose: pose).background(Color.black), "pose-\(name)", in: folder)
    }
    for (name, look) in [
      ("locked", VPNEarLook.locked), ("connecting", .connecting(looping: true)),
      ("dropped", .dropped), ("alert", .alert),
    ] {
      let strip = HStack(spacing: 0) {
        Color.black.frame(width: 60, height: 32)
        VPNLockEar(look: look, shot: nil, height: 32, label: "")
        Color(white: 0.92).frame(width: 40, height: 32)
      }
      .background(Color(white: 0.92))
      try save(strip, "ear-\(name)", in: folder)
    }
    let moments: [(String, VPNMoment, LockPose, Bool)] = [
      ("connected", .connected, .open, true), ("dropped", .dropped, .closed, true),
      ("failed", .failed(reason: nil), .open, true), ("connecting", .connecting, .open, true),
    ]
    for (name, moment, from, slump) in moments {
      let (t, loop) = LockMoves.moment(
        moment, from: from, entering: false, looping: true, slump: slump, ring: true)
      let end = loop == nil ? t.duration : t.duration + LockMoves.loopPeriod
      let times = Array(stride(from: 0.0, through: end + 0.001, by: 0.04))
      let film = HStack(spacing: 2) {
        ForEach(times.indices, id: \.self) { i in
          let s = times[i]
          let pose = s <= t.duration
            ? t.pose(at: s) : (loop?.pose(at: s - t.duration) ?? t.end)
          PadlockGlyph(pose: pose, ring: true).background(Color.black)
        }
      }
      try save(film, "moment-\(name)", in: folder)
    }
  }

  // MARK: Rendering

  private static func isJade(_ c: NSColor) -> Bool {
    c.alphaComponent > 0.5 && c.greenComponent > 0.65 && c.blueComponent > 0.5
      && c.redComponent < 0.4
  }

  private static func isClassicRed(_ c: NSColor) -> Bool {
    c.alphaComponent > 0.5 && c.redComponent > 0.85 && c.greenComponent < 0.4
      && c.blueComponent < 0.35
  }

  private static func isColorblindRed(_ c: NSColor) -> Bool {
    c.alphaComponent > 0.5 && c.redComponent > 0.85 && c.greenComponent > 0.35
      && c.greenComponent < 0.6 && c.blueComponent > 0.4 && c.blueComponent < 0.65
  }

  /// The hollow lock's white 0.62 ink on black.
  private static func isGreyInk(_ c: NSColor) -> Bool {
    c.alphaComponent > 0.5 && c.redComponent > 0.4 && abs(c.redComponent - c.greenComponent) < 0.08
      && abs(c.greenComponent - c.blueComponent) < 0.08
  }

  private static func isBlack(_ c: NSColor) -> Bool {
    c.alphaComponent > 0.9 && c.redComponent < 0.05 && c.greenComponent < 0.05
      && c.blueComponent < 0.05
  }

  private struct Image {
    let rep: NSBitmapImageRep
    let scale: CGFloat

    func count(x: Range<Int>? = nil, where matches: (NSColor) -> Bool) -> Int {
      let xs = x ?? 0..<rep.pixelsWide
      var n = 0
      for px in xs where px < rep.pixelsWide {
        for py in 0..<rep.pixelsHigh {
          if let color = rep.colorAt(x: px, y: py)?.usingColorSpace(.sRGB), matches(color) {
            n += 1
          }
        }
      }
      return n
    }
  }

  private func render(_ view: some View, theme: NotchTheme, scale: CGFloat = 4) throws -> Image {
    let renderer = ImageRenderer(content: view.environment(\.notchTheme, theme))
    renderer.scale = scale
    let cg = try XCTUnwrap(renderer.cgImage)
    return Image(rep: NSBitmapImageRep(cgImage: cg), scale: scale)
  }

  private func save(_ view: some View, _ name: String, in folder: URL) throws {
    let image = try render(view, theme: .classic, scale: 8)
    let png = try XCTUnwrap(image.rep.representation(using: .png, properties: [:]))
    try png.write(to: folder.appendingPathComponent("\(name).png"))
  }
}
