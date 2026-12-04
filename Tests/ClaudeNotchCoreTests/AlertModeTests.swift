import ClaudeNotchCore
import XCTest

/// Normal / Quiet / Meeting, as the user approved them in the mock: what each mode shows and
/// sounds, which level wins, and the 30 s hold after a call.
final class AlertModeTests: XCTestCase {
  // MARK: What each mode shows and sounds (the mock's table)

  func testNormalShowsEverythingAndPlaysSounds() {
    for kind in ["permission", "question", "plan", "waiting", "done", "error"] {
      XCTAssertTrue(AlertMode.normal.shows(kind: kind), kind)
    }
    XCTAssertTrue(AlertMode.normal.playsSounds)
    XCTAssertTrue(AlertMode.normal.showsModuleNotes)
    XCTAssertFalse(AlertMode.normal.marksOnly)
    XCTAssertTrue(AlertMode.normal.showsWings)
  }

  /// Questions and permission requests pop up as a small mark, without a sound; Done and
  /// Error wait in the panel; the timer and calendar chimes and notes are off.
  func testQuietShowsOnlyWhatBlocksClaudeSilently() {
    for kind in ["permission", "question", "plan", "waiting"] {
      XCTAssertTrue(AlertMode.quiet.shows(kind: kind), kind)
    }
    XCTAssertFalse(AlertMode.quiet.shows(kind: "done"))
    XCTAssertFalse(AlertMode.quiet.shows(kind: "error"))
    XCTAssertFalse(AlertMode.quiet.playsSounds)
    XCTAssertFalse(AlertMode.quiet.showsModuleNotes)
    XCTAssertTrue(AlertMode.quiet.marksOnly)
    XCTAssertTrue(AlertMode.quiet.showsWings)
  }

  func testMeetingShowsNothingAndIsSilent() {
    for kind in ["permission", "question", "plan", "waiting", "done", "error"] {
      XCTAssertFalse(AlertMode.meeting.shows(kind: kind), kind)
    }
    XCTAssertFalse(AlertMode.meeting.playsSounds)
    XCTAssertFalse(AlertMode.meeting.showsModuleNotes)
    XCTAssertFalse(AlertMode.meeting.showsWings)
  }

  func testOrder() {
    XCTAssertLessThan(AlertMode.normal, .quiet)
    XCTAssertLessThan(AlertMode.quiet, .meeting)
  }

  // MARK: Which level wins (the mock's cases)

  private func resolve(
    chosen: AlertMode = .normal, dnd: Bool = false, dndMeans: AlertMode = .quiet,
    detect: Bool = true, mic: Bool = false, camera: Bool = false
  ) -> AlertState {
    AlertModes.resolve(
      chosen: chosen, focusOn: dnd, dndMeans: dndMeans, detectCalls: detect, microphone: mic,
      camera: camera)
  }

  func testNothingAutomaticKeepsTheUsersChoice() {
    XCTAssertEqual(resolve(), AlertState(mode: .normal, reason: nil, floor: .normal))
    XCTAssertEqual(
      resolve(chosen: .quiet), AlertState(mode: .quiet, reason: nil, floor: .normal))
  }

  func testDoNotDisturbGivesQuietOrMeetingAsChosen() {
    XCTAssertEqual(resolve(dnd: true), AlertState(mode: .quiet, reason: .focus, floor: .quiet))
    XCTAssertEqual(
      resolve(dnd: true, dndMeans: .meeting),
      AlertState(mode: .meeting, reason: .focus, floor: .meeting))
  }

  func testMicrophoneGivesQuietAndCameraGivesMeeting() {
    XCTAssertEqual(resolve(mic: true), AlertState(mode: .quiet, reason: .microphone, floor: .quiet))
    XCTAssertEqual(
      resolve(camera: true), AlertState(mode: .meeting, reason: .camera, floor: .meeting))
    XCTAssertEqual(
      resolve(mic: true, camera: true),
      AlertState(mode: .meeting, reason: .camera, floor: .meeting))
  }

  func testDetectionOffIgnoresMicrophoneAndCamera() {
    XCTAssertEqual(
      resolve(detect: false, mic: true, camera: true),
      AlertState(mode: .normal, reason: nil, floor: .normal))
  }

  /// Meeting chosen by hand wins over a Focus that means Quiet; the Focus is still the floor.
  func testAStrongerOwnChoiceWins() {
    XCTAssertEqual(
      resolve(chosen: .meeting, dnd: true),
      AlertState(mode: .meeting, reason: nil, floor: .quiet))
  }

  /// Equal levels: the reason named is the Focus first, then the camera.
  func testEqualAutomaticLevelsNameTheFocusFirst() {
    XCTAssertEqual(
      resolve(dnd: true, dndMeans: .meeting, camera: true).reason, .focus)
    XCTAssertEqual(resolve(dnd: true, mic: true).reason, .focus)
  }

  /// Quiet chosen by hand and a microphone in use: the user's choice decides (no reason), so
  /// nothing says Quiet ends with the call.
  func testAnEqualOwnChoiceDecides() {
    XCTAssertEqual(
      resolve(chosen: .quiet, mic: true), AlertState(mode: .quiet, reason: nil, floor: .quiet))
    XCTAssertEqual(
      resolve(chosen: .meeting, camera: true),
      AlertState(mode: .meeting, reason: nil, floor: .meeting))
  }

  // MARK: Stored values

  func testAnOldSilentModeBecomesQuiet() {
    XCTAssertEqual(AlertMode.stored(nil, legacySilent: true), .quiet)
    XCTAssertEqual(AlertMode.stored(nil, legacySilent: false), .normal)
    XCTAssertEqual(AlertMode.stored(nil, legacySilent: nil), .normal)
    XCTAssertEqual(AlertMode.stored("meeting", legacySilent: true), .meeting)
    XCTAssertEqual(AlertMode.stored("bogus", legacySilent: nil), .normal)
  }

  func testDoNotDisturbMeansQuietUnlessMeetingIsSaved() {
    XCTAssertEqual(AlertModes.dndMeans(stored: nil), .quiet)
    XCTAssertEqual(AlertModes.dndMeans(stored: "meeting"), .meeting)
    XCTAssertEqual(AlertModes.dndMeans(stored: "normal"), .quiet)
    XCTAssertTrue(AlertModes.detectCalls(stored: nil))
    XCTAssertFalse(AlertModes.detectCalls(stored: false))
  }

  // MARK: The line under the picker

  func testTheLineSaysWhy() {
    let auto = AlertState(mode: .meeting, reason: .camera, floor: .meeting)
    XCTAssertEqual(ModeLine.now(state: auto, quietNow: true, quietEnd: 8), .automatic(.meeting, .camera))
    let normal = AlertState(mode: .normal, reason: nil, floor: .normal)
    XCTAssertEqual(ModeLine.now(state: normal, quietNow: true, quietEnd: 8), .quietHours(untilHour: 8))
    XCTAssertEqual(ModeLine.now(state: normal, quietNow: false, quietEnd: 8), .describes(.normal))
    let quiet = AlertState(mode: .quiet, reason: nil, floor: .normal)
    XCTAssertEqual(ModeLine.now(state: quiet, quietNow: true, quietEnd: 8), .describes(.quiet))
  }

  /// In the 30 s after a call the line says the call is over and the mode ends soon; a Focus
  /// has no hold, so it never says that.
  func testTheLineSaysACallIsEnding() {
    let camera = AlertState(mode: .meeting, reason: .camera, floor: .meeting)
    XCTAssertEqual(
      ModeLine.now(state: camera, quietNow: false, quietEnd: 8, ending: true),
      .ending(.meeting, .camera))
    let focus = AlertState(mode: .quiet, reason: .focus, floor: .quiet)
    XCTAssertEqual(
      ModeLine.now(state: focus, quietNow: false, quietEnd: 8, ending: true),
      .automatic(.quiet, .focus))
  }

  // MARK: The hold after a call

  private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

  func testOnCountsAtOnceAndOffWaits30Seconds() {
    var hold = CallHold()
    XCTAssertNil(hold.update(microphone: true, camera: false, at: t0))
    XCTAssertTrue(hold.microphone)

    XCTAssertFalse(hold.microphoneEnding)
    let wake = hold.update(microphone: false, camera: false, at: t0.addingTimeInterval(10))
    XCTAssertEqual(wake, t0.addingTimeInterval(40))
    XCTAssertTrue(hold.microphone, "held during the 30 s")
    XCTAssertTrue(hold.microphoneEnding)
    XCTAssertFalse(hold.cameraEnding)

    XCTAssertNotNil(hold.update(microphone: false, camera: false, at: t0.addingTimeInterval(39)))
    XCTAssertTrue(hold.microphone)
    XCTAssertNil(hold.update(microphone: false, camera: false, at: t0.addingTimeInterval(40)))
    XCTAssertFalse(hold.microphone)
    XCTAssertFalse(hold.microphoneEnding)
  }

  func testComingBackWithinTheHoldCancelsIt() {
    var hold = CallHold()
    _ = hold.update(microphone: false, camera: true, at: t0)
    _ = hold.update(microphone: false, camera: false, at: t0.addingTimeInterval(5))
    XCTAssertNil(hold.update(microphone: false, camera: true, at: t0.addingTimeInterval(20)))
    // Off again: a fresh 30 s from now, not from the first stop.
    XCTAssertEqual(
      hold.update(microphone: false, camera: false, at: t0.addingTimeInterval(25)),
      t0.addingTimeInterval(55))
    XCTAssertTrue(hold.camera)
  }

  func testTheEarliestHoldWakesFirst() {
    var hold = CallHold()
    _ = hold.update(microphone: true, camera: true, at: t0)
    _ = hold.update(microphone: false, camera: true, at: t0.addingTimeInterval(1))
    XCTAssertEqual(
      hold.update(microphone: false, camera: false, at: t0.addingTimeInterval(20)),
      t0.addingTimeInterval(31))
  }

  func testNothingHeldNeverWakes() {
    var hold = CallHold()
    XCTAssertNil(hold.update(microphone: false, camera: false, at: t0))
    XCTAssertFalse(hold.microphone)
    XCTAssertFalse(hold.camera)
  }
}
