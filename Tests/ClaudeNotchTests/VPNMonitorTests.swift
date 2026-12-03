import AppKit
import ClaudeNotchCore
import XCTest

@testable import ClaudeNotch

/// A tunnel source the test drives by hand.
@MainActor
private final class FakeTunnelSource: VPNTunnelSource {
  var tunnel: VPNTunnel?
  /// This many starts fail (as the dynamic store can) before one works.
  var failingStarts = 0
  private(set) var starts = 0
  private(set) var stops = 0
  private var onChange: (@MainActor (VPNTunnel?) -> Void)?

  init(_ tunnel: VPNTunnel? = nil) { self.tunnel = tunnel }

  func start(onChange: @escaping @MainActor (VPNTunnel?) -> Void) -> Bool {
    starts += 1
    if failingStarts > 0 {
      failingStarts -= 1
      return false
    }
    self.onChange = onChange
    onChange(tunnel)
    return true
  }

  func stop() {
    stops += 1
    onChange = nil
  }

  /// An interface event: the watcher looks again and sees `tunnel`.
  func change(to tunnel: VPNTunnel?) {
    self.tunnel = tunnel
    onChange?(tunnel)
  }
}

/// Whether the panel shows its footer, flipped by a test.
@MainActor
private final class PanelFlag {
  var open = true
}

/// The VPN module's app side: the watcher's verdicts and the sender's reports reach the
/// tracker, the views get a status and a one-shot trigger, and moments play only in Normal.
@MainActor
final class VPNMonitorTests: XCTestCase {
  private let workVPN = VPNTunnel(interface: "utun4", address: "10.8.0.6", serviceName: "Work VPN")
  private var clockNow = Date(timeIntervalSince1970: 1_800_000_000)
  private var monitors: [VPNMonitor] = []

  private func monitor(_ source: FakeTunnelSource, mode: AlertMode = .normal) -> VPNMonitor {
    let m = VPNMonitor(source: source, clock: { [unowned self] in self.clockNow })
    m.alertMode = { mode }
    monitors.append(m)
    return m
  }

  override func tearDown() async throws {
    // No wake task outlives its test.
    for m in monitors { m.setEnabled(false) }
    monitors = []
  }

  func testOffTakesNoReportAndStartsNothing() {
    let source = FakeTunnelSource(workVPN)
    let m = monitor(source)
    XCTAssertFalse(m.receive(VPNReport(state: .connected)), "the route answers 503")
    XCTAssertEqual(source.starts, 0)
    XCTAssertEqual(m.status, VPNStatus())
  }

  /// At launch with a VPN already up the ear just appears: connected, no moment.
  func testATunnelAlreadyUpIsTheBaselineWithNoMoment() {
    let source = FakeTunnelSource(workVPN)
    let m = monitor(source)
    var played: [VPNMoment] = []
    m.onMoment = { played.append($0) }
    m.setEnabled(true)
    XCTAssertEqual(source.starts, 1)
    XCTAssertEqual(m.status.phase, .connected(since: clockNow))
    XCTAssertEqual(m.status.name, "Work VPN")
    XCTAssertEqual(m.status.address, "10.8.0.6")
    XCTAssertNil(m.oneShot)
    XCTAssertEqual(played, [])
  }

  func testAReportPlaysItsMomentWithAGrowingID() {
    let m = monitor(FakeTunnelSource())
    var played: [VPNMoment] = []
    m.onMoment = { played.append($0) }
    m.setEnabled(true)
    XCTAssertTrue(m.receive(VPNReport(state: .connecting, name: "Work VPN")))
    XCTAssertEqual(m.status.phase, .connecting(since: clockNow, heard: clockNow))
    XCTAssertEqual(m.oneShot?.moment, .connecting)
    XCTAssertEqual(m.oneShot?.id, 1)
    clockNow += 5
    XCTAssertTrue(m.receive(VPNReport(state: .failed, reason: "login rejected")))
    XCTAssertEqual(m.oneShot?.moment, .failed(reason: "login rejected"))
    XCTAssertEqual(m.oneShot?.id, 2)
    XCTAssertEqual(m.now, clockNow, "views re-render with the report's time")
    XCTAssertEqual(played, [.connecting, .failed(reason: "login rejected")])
  }

  /// Quiet and Meeting: the state still changes (the panel shows it), but nothing plays.
  func testMomentsDoNotPlayOutsideNormal() {
    for mode in [AlertMode.quiet, .meeting] {
      let m = monitor(FakeTunnelSource(), mode: mode)
      var played: [VPNMoment] = []
      m.onMoment = { played.append($0) }
      m.setEnabled(true)
      XCTAssertTrue(m.receive(VPNReport(state: .failed, name: "Work VPN")))
      XCTAssertEqual(m.status.phase, .failed(at: clockNow, reason: nil), "\(mode)")
      XCTAssertNil(m.oneShot, "\(mode)")
      XCTAssertEqual(played, [], "\(mode)")
    }
  }

  func testOpeningThePanelSeesAFailure() {
    let m = monitor(FakeTunnelSource())
    m.setEnabled(true)
    _ = m.receive(VPNReport(state: .failed))
    XCTAssertFalse(m.status.failedSeen)
    m.markSeen()
    XCTAssertTrue(m.status.failedSeen)
  }

  /// A failure that arrives while the open panel shows its footer is seen there and then: no
  /// red lock waits for the panel to close.
  func testAFailureWhileThePanelShowsItIsSeen() {
    let m = monitor(FakeTunnelSource())
    let panel = PanelFlag()
    m.panelShowsFooter = { panel.open }
    m.setEnabled(true)
    _ = m.receive(VPNReport(state: .failed, reason: "login rejected"))
    XCTAssertTrue(m.status.failedSeen)
    panel.open = false
    _ = m.receive(VPNReport(state: .failed, reason: "timeout"))
    XCTAssertFalse(m.status.failedSeen, "with the panel closed it waits to be seen")
  }

  /// The watcher could not start: the module does not sit there dead. It is tried again, on
  /// its own after a wait and when the module is turned on again.
  func testAWatcherThatDidNotStartIsTriedAgain() async throws {
    let source = FakeTunnelSource(workVPN)
    source.failingStarts = 2
    let m = monitor(source)
    m.retryDelay = .milliseconds(10)
    m.setEnabled(true)
    XCTAssertFalse(m.watching)
    XCTAssertEqual(m.status.phase, .off)
    m.setEnabled(true)
    XCTAssertEqual(source.starts, 2, "on again: tried at once")
    let deadline = Date().addingTimeInterval(5)
    while !m.watching, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(m.watching)
    XCTAssertEqual(source.starts, 3)
    XCTAssertEqual(m.status.phase, .connected(since: clockNow))
  }

  func testTurningItOffStopsTheWatcherAndForgets() {
    let source = FakeTunnelSource(workVPN)
    let m = monitor(source)
    m.setEnabled(true)
    _ = m.receive(VPNReport(state: .failed))
    m.setEnabled(false)
    XCTAssertEqual(source.stops, 1)
    XCTAssertEqual(m.status, VPNStatus())
    XCTAssertNil(m.oneShot)
    XCTAssertFalse(m.receive(VPNReport(state: .connected)))
    // On again: a fresh baseline, the tunnel just shows.
    m.setEnabled(true)
    XCTAssertEqual(source.starts, 2)
    XCTAssertEqual(m.status.phase, .connected(since: clockNow))
    XCTAssertNil(m.oneShot)
  }

  /// A tunnel that comes up is connected after the debounce, by the one scheduled wake (no
  /// polling), and plays the click.
  func testATunnelThatComesUpClicksAfterTheDebounce() async throws {
    let source = FakeTunnelSource()
    let m = VPNMonitor(source: source)
    monitors.append(m)
    m.setEnabled(true)
    XCTAssertEqual(m.status.phase, .off)
    source.change(to: workVPN)
    XCTAssertEqual(m.status.phase, .off, "waits for the debounce")
    // The real clock and the real wake: wait for it with room for a busy machine.
    let deadline = Date().addingTimeInterval(10)
    while m.status.phase == .off, Date() < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    guard case .connected = m.status.phase else {
      return XCTFail("still \(m.status.phase)")
    }
    XCTAssertEqual(m.oneShot?.moment, .connected)
  }
}

/// The VPN sender's copy in Application Support (`HookInstaller.installVPNSender`), written to a
/// scratch folder.
@MainActor
final class VPNSenderCopyTests: XCTestCase {
  private var scratch: URL!
  private let script = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("hooks/claude-notch-vpn.sh")

  override func setUp() async throws {
    scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("cnvpn-copy-\(UUID().uuidString.prefix(8))", isDirectory: true)
  }

  override func tearDown() async throws {
    try? FileManager.default.removeItem(at: scratch)
  }

  func testItIsPutThereExecutableAndRefreshed() throws {
    let dest = scratch.appendingPathComponent("Support/claude-notch-vpn.sh")
    HookInstaller.installVPNSender(from: script, to: dest)
    XCTAssertEqual(try Data(contentsOf: dest), try Data(contentsOf: script))
    let mode = try FileManager.default.attributesOfItem(atPath: dest.path)[.posixPermissions] as? Int
    XCTAssertEqual(mode, 0o755)
    // An older copy is replaced by this version's.
    try Data("old".utf8).write(to: dest)
    HookInstaller.installVPNSender(from: script, to: dest)
    XCTAssertEqual(try Data(contentsOf: dest), try Data(contentsOf: script))
    let left = try FileManager.default.contentsOfDirectory(atPath: dest.deletingLastPathComponent().path)
    XCTAssertEqual(left, ["claude-notch-vpn.sh"], "no temporary file is left")
  }

  func testNothingWithoutABundledCopy() {
    let dest = scratch.appendingPathComponent("Support/claude-notch-vpn.sh")
    HookInstaller.installVPNSender(from: nil, to: dest)
    XCTAssertFalse(FileManager.default.fileExists(atPath: dest.path))
  }
}

/// Settings > Modules > VPN: on by default, saved under `module.vpn`.
@MainActor
final class VPNSettingsTests: XCTestCase {
  private var suite = ""
  private var defaults: UserDefaults!

  override func setUp() async throws {
    suite = "claudenotch.tests.vpn.\(UUID().uuidString)"
    defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
  }

  override func tearDown() async throws {
    defaults.removePersistentDomain(forName: suite)
    CFPreferencesAppSynchronize(suite as CFString)
    try? FileManager.default.removeItem(
      at: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Preferences/\(suite).plist"))
  }

  func testOnByDefaultAndSaved() {
    let settings = NotchSettings(defaults: defaults)
    XCTAssertTrue(settings.vpnEnabled)
    settings.vpnEnabled = false
    XCTAssertEqual(defaults.object(forKey: "module.vpn") as? Bool, false)
    XCTAssertFalse(NotchSettings(defaults: defaults).vpnEnabled)
  }
}

/// The real interface watcher on this Mac: getifaddrs is read and grouped, and the store
/// starts and stops cleanly (whatever VPN is up or not).
@MainActor
final class VPNWatcherTests: XCTestCase {
  func testTheLoopbackInterfaceIsRead() throws {
    let lo = try XCTUnwrap(VPNWatcher.interfaces().first { $0.name == "lo0" })
    XCTAssertTrue(lo.isUp)
    XCTAssertTrue(lo.ipv4.contains("127.0.0.1"), "\(lo.ipv4)")
    XCTAssertFalse(VPNInterfaceRule.isTunnel(lo))
  }

  func testStartReportsAtOnceAndStopCleansUp() {
    let watcher = VPNWatcher()
    var calls = 0
    XCTAssertTrue(watcher.start { _ in calls += 1 })
    XCTAssertEqual(calls, 1, "the baseline comes at once")
    XCTAssertTrue(watcher.running)
    watcher.stop()
    XCTAssertFalse(watcher.running)
  }
}
