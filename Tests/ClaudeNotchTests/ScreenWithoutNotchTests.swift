import AppKit
import ClaudeNotchCore
import SwiftUI
import XCTest

@testable import ClaudeNotch

@MainActor
final class ScreenWithoutNotchTests: XCTestCase {
  private static let external = NotchGeometry(
    displayID: 7, screenFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080), notchWidth: 180,
    notchHeight: 30, hasNotch: false, bandHeight: 30)

  private var suite = ""
  private var defaults: UserDefaults!

  override func setUp() async throws {
    suite = "claudenotch.tests.external.\(UUID().uuidString)"
    defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
  }

  override func tearDown() async throws {
    defaults.removePersistentDomain(forName: suite)
    CFPreferencesAppSynchronize(suite as CFString)
    try? FileManager.default.removeItem(
      at: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Preferences/\(suite).plist"))
  }

  func testOnlyTheDefaultModeRestsEmptyAndOnlyWithoutANotch() {
    XCTAssertTrue(DisplayMode.notchOnly.restsEmpty(hasNotch: false))
    XCTAssertFalse(DisplayMode.notchOnly.restsEmpty(hasNotch: true))
    XCTAssertFalse(DisplayMode.automatic.restsEmpty(hasNotch: false))
    XCTAssertFalse(DisplayMode.all.restsEmpty(hasNotch: false))
  }

  func testAtRestItDrawsNothingAndTakesNoClicksWhileChatsRun() throws {
    let surface = makeSurface(restsEmpty: true, mode: .collapsed)
    XCTAssertFalse(surface.state.visible)
    XCTAssertEqual(surface.hitRects(hasSessions: true), [])
    XCTAssertEqual(try paintedRows(surface), [])
  }

  func testAChosenPillStillShowsWithItsStatusLine() throws {
    let surface = makeSurface(restsEmpty: false, mode: .collapsed)
    XCTAssertFalse(surface.hitRects(hasSessions: true).isEmpty)
    XCTAssertGreaterThan(try XCTUnwrap(paintedRows(surface).max()), 30)
  }

  func testANeedForTheUserShowsInTheMenuBarAndNothingBelowIt() throws {
    let surface = makeSurface(restsEmpty: true, mode: .peek)
    XCTAssertTrue(surface.state.visible)
    let painted = try paintedRows(surface)
    XCTAssertFalse(painted.isEmpty)
    XCTAssertLessThanOrEqual(try XCTUnwrap(painted.max()), 30)
  }

  func testTheOpenPanelStillShows() {
    XCTAssertTrue(makeSurface(restsEmpty: true, mode: .expanded).state.visible)
  }

  private func makeSurface(restsEmpty: Bool, mode: NotchMode) -> NotchSurface {
    _ = NSApplication.shared
    let store = SessionStore()
    store.handleEvent(
      HookEvent(name: "SessionStart", sessionID: "s1", cwd: "/tmp/proj"), termProgram: nil)
    store.handleEvent(
      HookEvent(name: "UserPromptSubmit", sessionID: "s1", cwd: "/tmp/proj"), termProgram: nil)
    XCTAssertTrue(store.hasVisibleSessions)
    let settings = NotchSettings(defaults: defaults)
    let modules = ModuleCenter(settings: settings)
    let ui = NotchUIState()
    let surface = NotchSurface(geometry: Self.external, isPrimary: true) {
      NotchRootView(
        store: store, ui: ui, settings: settings, modules: modules, surface: $0,
        actions: NotchActions())
    }
    surface.panel.orderOut(nil)
    surface.state.restsEmpty = restsEmpty
    surface.state.mode = mode
    surface.state.visible = surface.state.shows(mode, hasSessions: true)
    return surface
  }

  private func paintedRows(_ surface: NotchSurface) throws -> [Int] {
    defer { surface.close() }
    let view = surface.hostingView
    view.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.6))
    let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    let scale = CGFloat(rep.pixelsHigh) / view.bounds.height
    return (0..<Int(80 * scale)).filter { y in
      (0..<rep.pixelsWide).contains { (rep.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.05 }
    }.map { Int((CGFloat($0) / scale).rounded(.down)) + 1 }
  }
}
