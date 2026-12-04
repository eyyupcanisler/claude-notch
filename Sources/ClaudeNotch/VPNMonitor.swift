import ClaudeNotchCore
import Foundation
import Observation

/// A VPN moment that plays, as the padlock views see it: `id` grows by one per moment (the
/// trigger), `at` is when it happened (a view that appears much later does not replay it).
struct VPNOneShot: Equatable {
  let moment: VPNMoment
  let id: Int
  let at: Date
}

/// The VPN module: the interface watcher and the sender's reports (POST /vpn) merged by
/// `VPNTracker`, published for the views. Event-driven: besides the watcher's events and the
/// reports, one scheduled wake exists only while a debounce, a hold or a linger waits
/// (`VPNTracker.nextWake`).
///
/// The views read `status` and `now` (`VPNEar.look`, `VPNFooter.make`) and play `oneShot`.
/// Moments follow the module-note rule: in Quiet and Meeting (`alertMode`) they do not play,
/// so `oneShot` and `onMoment` see only the moments that play; `status` always follows.
@MainActor
@Observable
final class VPNMonitor {
  /// What the views draw: the phase and which VPN it is.
  private(set) var status = VPNStatus()
  /// When `status` was last published (or a wake passed): views give it to `VPNEar.look` and
  /// `VPNFooter.make`, so a time-based change (the dropped ear leaving, the connecting loop
  /// resting) re-renders them.
  private(set) var now = Date()
  /// The newest moment that plays, with an id that grows by one each time: the trigger for
  /// the padlock's one-shot animations (connecting enters its loop, connected, dropped,
  /// failed). nil until the first one.
  private(set) var oneShot: VPNOneShot?
  /// The module is on (Settings > Modules > VPN).
  private(set) var enabled = false

  /// A moment that plays (Normal only). The module center turns a failure into a wing note.
  @ObservationIgnored var onMoment: (@MainActor (VPNMoment) -> Void)?
  /// The alert mode right now (`NotchSettings.mode`); moments play only where
  /// `VPNMoment.plays(in:)` allows.
  @ObservationIgnored var alertMode: @MainActor () -> AlertMode = { .normal }
  /// The open panel shows the VPN footer right now: a failure that arrives then is seen at
  /// once (its red ear does not wait for the panel to close).
  @ObservationIgnored var panelShowsFooter: @MainActor () -> Bool = { false }
  /// The watcher is running (it can fail to start; it is then tried again after
  /// `retryDelay`, doubling up to `maxRetryDelay`, while the module stays on).
  private(set) var watching = false
  /// The first wait before trying a watcher that did not start again.
  @ObservationIgnored var retryDelay: Duration = .seconds(10)
  static let maxRetryDelay: Duration = .seconds(300)

  @ObservationIgnored private var tracker = VPNTracker()
  @ObservationIgnored private let source: VPNTunnelSource
  @ObservationIgnored private var wake: Task<Void, Never>?
  @ObservationIgnored private var retry: Task<Void, Never>?
  @ObservationIgnored private var nextOneShotID = 0
  /// Injected in tests: the clock the tracker is given.
  @ObservationIgnored private let clock: @MainActor () -> Date

  init(source: VPNTunnelSource = VPNWatcher(), clock: @escaping @MainActor () -> Date = { Date() }) {
    self.source = source
    self.clock = clock
  }

  /// On: starts the watcher (its first verdict is the tracker's baseline: a VPN already up
  /// just shows, with no moment). Off: stops it and forgets everything. On again while the
  /// watcher could not start: tries it again now.
  func setEnabled(_ on: Bool) {
    guard on != enabled else {
      if on, !watching { startWatching() }
      return
    }
    enabled = on
    wake?.cancel()
    wake = nil
    retry?.cancel()
    retry = nil
    tracker = VPNTracker()
    if on {
      startWatching()
    } else {
      source.stop()
      watching = false
      status = VPNStatus()
      now = clock()
      oneShot = nil
    }
  }

  /// Starts the watcher; when it cannot start, tries again later (only then is there a timer).
  private func startWatching(after delay: Duration? = nil) {
    retry?.cancel()
    retry = nil
    watching = source.start { [weak self] tunnel in self?.observe(tunnel) }
    guard !watching else { return }
    let wait = delay ?? retryDelay
    retry = Task { [weak self] in
      try? await Task.sleep(for: wait)
      guard !Task.isCancelled, let self, self.enabled, !self.watching else { return }
      self.startWatching(after: min(wait * 2, Self.maxRetryDelay))
    }
  }

  /// A validated sender report. false when the module is off (the route answers 503, so the
  /// sender's caller falls back to its own banner).
  func receive(_ report: VPNReport) -> Bool {
    guard enabled else { return false }
    let t = clock()
    let moment = tracker.receive(report, at: t)
    if report.state == .failed, panelShowsFooter() { tracker.markSeen() }
    publish(moment, at: t)
    return true
  }

  /// The panel was opened: a failure is seen (the red lock goes).
  func markSeen() {
    guard enabled else { return }
    tracker.markSeen()
    let next = tracker.status
    if next != status { status = next }
  }

  private func observe(_ tunnel: VPNTunnel?) {
    guard enabled else { return }
    let t = clock()
    publish(tracker.observe(tunnel, at: t), at: t)
  }

  /// Publishes the tracker's status (only when it changed, or a moment or a wake asks for a
  /// re-render), plays the moment if the mode lets it, and reschedules the one wake.
  private func publish(_ moment: VPNMoment?, at t: Date, force: Bool = false) {
    let next = tracker.status
    if force || moment != nil || next != status {
      now = t
      if next != status { status = next }
    }
    if let moment, moment.plays(in: alertMode()) {
      nextOneShotID += 1
      oneShot = VPNOneShot(moment: moment, id: nextOneShotID, at: t)
      onMoment?(moment)
    }
    scheduleWake(after: t)
  }

  private func scheduleWake(after t: Date) {
    wake?.cancel()
    wake = nil
    guard let at = tracker.nextWake(after: t) else { return }
    // A little past the moment, so the tracker sees it as due.
    let delay = max(0, at.timeIntervalSince(clock())) + 0.02
    wake = Task { [weak self] in
      try? await Task.sleep(for: .seconds(delay))
      guard !Task.isCancelled, let self, self.enabled else { return }
      let t = self.clock()
      self.publish(self.tracker.advance(to: t), at: t, force: true)
    }
  }
}
