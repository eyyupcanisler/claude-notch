import AppKit
import ClaudeNotchCore
import EventKit
import IOKit.ps
import Observation

/// Calendar permission as the module sees it.
enum CalendarAccess: Equatable {
  case off
  case asking
  case granted
  case denied
}

/// The non-Claude modules: calendar reminders, the focus timer, battery notes. Event-driven
/// only: EventKit change notifications plus one scheduled wake, one timer task, the IOKit
/// power-source notification. Each module allocates nothing while it is switched off.
@MainActor
@Observable
final class ModuleCenter {
  @ObservationIgnored private let settings: NotchSettings
  /// A note for the peek (the controller decides whether it shows).
  @ObservationIgnored var onNote: (@MainActor (ModuleNote) -> Void)?

  // MARK: Calendar state
  private(set) var calendarAccess: CalendarAccess = .off
  private(set) var nextEvent: CalendarItem?
  @ObservationIgnored private var eventStore: EKEventStore?
  @ObservationIgnored private var events: [CalendarItem] = []
  @ObservationIgnored private var reminded: Set<String> = []
  @ObservationIgnored private var calendarObservers: [NSObjectProtocol] = []
  @ObservationIgnored private var calendarWake: Task<Void, Never>?

  // MARK: Timer state
  private(set) var timer: FocusTimer
  /// Minutes being chosen in the tile ("Custom duration…"), nil when not choosing.
  private(set) var timerDraft: Int?
  /// Set while the timer runs a Pomodoro cycle (focus / breaks), nil for a plain timer.
  private(set) var pomodoro: Pomodoro?
  @ObservationIgnored private var timerTask: Task<Void, Never>?
  /// A phase ended (a break started, a break or the timer ended) and the user has not seen it
  /// yet: the timer's ears turn violet until they open the notch, click the timer or start
  /// the next phase (`acknowledgeTimerAlarm`). Seen also in a Focus, when no sound plays and
  /// no note shows; with the chime muted the trackpad answers a resting finger with pulses.
  private(set) var timerAlarm: TimerAlarm?
  /// Notices a finger resting on the trackpad while a muted alarm waits.
  @ObservationIgnored private let trackpad = TrackpadWatch()
  @ObservationIgnored private var pulseWindowTask: Task<Void, Never>?
  /// After `TimerAlarm.pulseWindow` the violet stays but stops breathing (no animation runs
  /// for hours while the user is away).
  private(set) var timerAlarmCalm = false
  @ObservationIgnored private var calmTask: Task<Void, Never>?
  /// Whether the user sees the timer right now (the open panel's list shows its tile): a new
  /// alarm is then seen at once. Set by the controller.
  @ObservationIgnored var timerSeenNow: (() -> Bool)?
  /// A plain timer that just ended keeps its ear out (00:00) for `doneLinger`.
  private(set) var timerDoneShowing = false
  @ObservationIgnored private var doneTask: Task<Void, Never>?
  static let doneLinger: Duration = .seconds(30)

  // MARK: Battery state
  @ObservationIgnored private var battery: BatteryMonitor?

  let spotify = SpotifyModule()
  let shelf = ShelfModule()
  let weather = WeatherModule()
  let usage = UsageModule()
  let google = GoogleCalendarModule()
  /// VPN state: the lock ear, the panel's footer and clasp (`VPNMonitor`).
  let vpn = VPNMonitor()

  /// What the VPN lock ear right of the notch shows now (nil: no ear). The steady lock in every
  /// mode, the moments' looks in Normal only (`VPNEar.look`).
  var vpnEarLook: VPNEarLook? { VPNEar.look(vpn.status, mode: settings.mode, at: vpn.now) }

  /// The open panel's VPN footer line now (nil: none), as `VPNFooter.make` builds it.
  func vpnFooter(revealed: Bool) -> VPNFooter? {
    VPNFooter.make(vpn.status, revealed: revealed, at: vpn.now)
  }

  /// Ears beside the notch while the panel is closed: Spotify is playing.
  var earsVisible: Bool { settings.spotifyEnabled && spotify.isPlaying }
  /// Full ears (cover + waveform) only on the desktop, where Finder's short menu leaves room;
  /// with any other app in front the thin ears (sound waves) stay clear of its menus.
  var earsFull: Bool {
    !settings.tuckEars || desktop.isRoomy || spotify.justChanged
  }

  let desktop = DesktopWatch()

  init(settings: NotchSettings) {
    self.settings = settings
    timer = FocusTimer(duration: TimeInterval(settings.timerMinutes * 60))
    vpn.alertMode = { [settings] in settings.mode }
    vpn.onMoment = { [weak self] moment in self?.vpnMoment(moment) }
    apply()
    track()
  }

  private func track() {
    withObservationTracking {
      _ = settings.calendarEnabled
      _ = settings.calendarGoogle
      _ = settings.calendarOwnAlerts
      _ = settings.timerEnabled
      _ = settings.timerMinutes
      _ = settings.batteryEnabled
      _ = settings.spotifyEnabled
      _ = settings.shelfEnabled
      _ = settings.shelfExpiry
      _ = settings.shelfDeletePinsWhenOff
      _ = settings.weatherEnabled
      _ = settings.usageEnabled
      _ = settings.vpnEnabled
    } onChange: { [weak self] in
      Task { @MainActor in
        self?.apply()
        self?.track()
      }
    }
  }

  private func apply() {
    spotify.setEnabled(settings.spotifyEnabled)
    shelf.configure(
      expiry: settings.shelfExpiry, deletePinsWhenOff: settings.shelfDeletePinsWhenOff)
    shelf.setEnabled(settings.shelfEnabled)
    weather.setEnabled(settings.weatherEnabled)
    usage.setEnabled(settings.usageEnabled)
    vpn.setEnabled(settings.vpnEnabled)
    if usage.onNote == nil {
      usage.onNote = { [weak self] note in self?.onNote?(note) }
    }
    if weather.onNote == nil {
      weather.onNote = { [weak self] note in self?.onNote?(note) }
    }
    if shelf.onImage == nil {
      shelf.onImage = { [weak self] item in self?.shelfNote(item) }
    }
    let useGoogle = settings.calendarEnabled && settings.calendarGoogle
    if google.onEvents == nil {
      google.onEvents = { [weak self] items in
        guard let self, self.settings.calendarEnabled, self.settings.calendarGoogle else { return }
        self.process(items)
      }
    }
    if useGoogle {
      // Only when switching over: a later settings change must not wipe Google's events.
      if eventStore != nil || calendarAccess != .off { disableCalendar() }
    } else if settings.calendarEnabled {
      enableCalendar()
    } else {
      disableCalendar()
    }
    if google.isEnabled != useGoogle, !useGoogle { events = []; nextEvent = nil }
    google.setEnabled(useGoogle)
    if !settings.timerEnabled { resetTimer() }
    if case .idle = timer.state { timer.duration = TimeInterval(settings.timerMinutes * 60) }
    if settings.batteryEnabled {
      if battery == nil {
        let m = BatteryMonitor { [weak self] event, reading, toFull in
          self?.batteryNote(event, reading: reading, toFull: toFull)
        }
        m.start()
        battery = m
      }
    } else {
      battery?.stop()
      battery = nil
    }
  }

  // MARK: - Calendar

  private func enableCalendar() {
    guard eventStore == nil, calendarAccess != .asking else { return }
    switch EKEventStore.authorizationStatus(for: .event) {
    case .fullAccess:
      startCalendar(EKEventStore())
    case .notDetermined:
      calendarAccess = .asking
      let store = EKEventStore()
      store.requestFullAccessToEvents { [weak self] granted, _ in
        Task { @MainActor in
          guard let self else { return }
          guard self.settings.calendarEnabled else {
            self.calendarAccess = .off
            return
          }
          if granted { self.startCalendar(EKEventStore()) } else { self.calendarAccess = .denied }
        }
      }
    default:
      calendarAccess = .denied
    }
  }

  private func startCalendar(_ store: EKEventStore) {
    eventStore = store
    calendarAccess = .granted
    let nc = NotificationCenter.default
    calendarObservers.append(
      nc.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
        Task { @MainActor in self?.reloadCalendar() }
      })
    calendarObservers.append(
      NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
      ) { [weak self] _ in
        Task { @MainActor in self?.reloadCalendar() }
      })
    reloadCalendar()
  }

  private func disableCalendar() {
    calendarWake?.cancel()
    calendarWake = nil
    for o in calendarObservers {
      NotificationCenter.default.removeObserver(o)
      NSWorkspace.shared.notificationCenter.removeObserver(o)
    }
    calendarObservers = []
    eventStore = nil
    events = []
    nextEvent = nil
    if calendarAccess != .asking { calendarAccess = .off }
  }

  /// macOS Calendar: fetches the next 12 hours (at most 60 events). Google: re-runs the
  /// reminders on the events it fetched last (it refreshes them itself every 5 min).
  private func reloadCalendar() {
    if settings.calendarGoogle {
      process(events)
      return
    }
    guard let store = eventStore else { return }
    let now = Date()
    let predicate = store.predicateForEvents(
      withStart: now.addingTimeInterval(-3600),
      end: now.addingTimeInterval(CalendarReminder.horizon), calendars: nil)
    process(
      store.events(matching: predicate).prefix(60).map { e in
        CalendarItem(
          id: "\(e.calendarItemIdentifier)@\(Int(e.startDate.timeIntervalSince1970))",
          title: e.title?.isEmpty == false ? e.title : loc("Event"), start: e.startDate,
          end: e.endDate, isAllDay: e.isAllDay, location: e.location,
          joinURL: e.url.flatMap { $0.scheme == "https" ? $0 : nil },
          alerts: e.hasAlarms
            ? (e.alarms ?? []).compactMap { a in
              a.absoluteDate.map { e.startDate.timeIntervalSince($0) } ?? -a.relativeOffset
            } : [])
      })
  }

  /// Fires due reminders on `items`, updates the tile, schedules one wake.
  private func process(_ items: [CalendarItem]) {
    let now = Date()
    events = items
    // Keys are "<event id>@<seconds before>": keep only those of events still listed.
    let ids = Set(events.map(\.id))
    reminded = reminded.filter { k in
      ids.contains(String(k[..<(k.lastIndex(of: "@") ?? k.endIndex)]))
    }
    let due = CalendarReminder.due(
      events, now: now, shown: reminded, useEventAlerts: settings.calendarOwnAlerts)
    reminded.formUnion(due.keys)
    for item in due.items {
      let until = CalendarReminder.untilText(item, now: now)
      let sub = [Self.clock(item.start), item.location].compactMap { $0 }.filter { !$0.isEmpty }
      onNote?(
        ModuleNote(
          source: .calendar, id: "cal:\(item.id):\(Int(now.timeIntervalSince1970))",
          title: item.title,
          subtitle: sub.joined(separator: " · "), digits: until.digits, unit: until.unit,
          link: item.joinURL, validUntil: item.start))
      // Quiet and Meeting drop the note (`NotchController.moduleNote`), and its chime with it.
      if settings.mode.playsSounds { settings.play("Tink") }
    }
    nextEvent = CalendarReminder.next(events, now: now)
    scheduleCalendarWake(now)
  }

  /// One wake: the next reminder, the current event's end, or in an hour at the latest (an
  /// event that enters the 12 h window).
  private func scheduleCalendarWake(_ now: Date) {
    calendarWake?.cancel()
    var wake = now.addingTimeInterval(3600)
    if let r = CalendarReminder.nextWake(
      events, now: now, shown: reminded, useEventAlerts: settings.calendarOwnAlerts)
    {
      wake = min(wake, r)
    }
    if let next = nextEvent {
      wake = min(wake, next.start > now ? next.start : next.end)
    }
    let delay = max(1, wake.timeIntervalSince(now))
    calendarWake = Task { [weak self] in
      try? await Task.sleep(for: .seconds(delay))
      guard !Task.isCancelled else { return }
      self?.reloadCalendar()
    }
  }

  static func clock(_ d: Date) -> String {
    d.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
  }

  /// Opens Calendar (tile click) or the calendar privacy pane (access denied).
  func openCalendar() {
    if calendarAccess == .denied,
      let url = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")
    {
      NSWorkspace.shared.open(url)
    } else if let app = NSWorkspace.shared.urlForApplication(
      withBundleIdentifier: "com.apple.iCal")
    {
      NSWorkspace.shared.openApplication(at: app, configuration: .init())
    }
  }

  // MARK: - Shelf switch

  /// Turning the shelf off now would delete pinned items ("Delete pinned items when the shelf
  /// is turned off" is on and some are pinned): the switch asks first, in the window and on
  /// the quick page.
  var shelfOffDeletesPins: Bool {
    settings.shelfEnabled && settings.shelfDeletePinsWhenOff && !shelf.pinned.isEmpty
  }

  // MARK: - Timer

  /// A timer runs or is paused: it shows while the panel is closed, beside or under the notch
  /// (`TimerStyle`).
  var timerShowing: Bool {
    switch timer.state {
    case .running, .paused: return settings.timerEnabled
    // A Pomodoro waiting for its next focus block keeps its ears (a play sign: start it from
    // the panel or with the shortcut); a plain timer's ear stays a little after it ends, and
    // as long as its alarm waits to be seen.
    case .finished:
      return settings.timerEnabled && (pomodoro != nil || timerDoneShowing || timerAlarm != nil)
    case .idle: return false
    }
  }

  /// Seconds the timer's ear shows: the time left, or the next focus block's length while a
  /// Pomodoro waits for it.
  func earSeconds(at now: Date) -> TimeInterval {
    if case .finished = timer.state, let p = pomodoro { return TimeInterval(p.minutes(p.phase) * 60) }
    return timer.remaining(at: now)
  }

  /// A Pomodoro between phases, waiting for the user to start the next one.
  var pomodoroWaiting: Bool {
    if case .finished = timer.state { return pomodoro != nil }
    return false
  }

  /// A phase ended: the alarm look starts; with the chime muted the trackpad answers touches
  /// for `TimerAlarm.pulseWindow` (a finger already resting on it answers at once).
  private func raiseTimerAlarm(muted: Bool) {
    stopTrackpad()
    calmTask?.cancel()
    // Seen at once (the open panel shows the timer's tile): no alarm, no trackpad watch.
    if timerSeenNow?() == true {
      timerAlarm = nil
      return
    }
    timerAlarm = TimerAlarm(raisedAt: Date(), muted: muted)
    timerAlarmCalm = false
    calmTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(TimerAlarm.pulseWindow))
      guard !Task.isCancelled else { return }
      self?.timerAlarmCalm = true
    }
    if muted {
      trackpad.onTouchDown = { [weak self] in self?.trackpadTouched() }
      if trackpad.start() {
        pulseWindowTask = Task { [weak self] in
          try? await Task.sleep(for: .seconds(TimerAlarm.pulseWindow))
          guard !Task.isCancelled else { return }
          self?.stopTrackpad()
        }
      }
    }
  }

  private func trackpadTouched() {
    guard let alarm = timerAlarm, alarm.answersTouch(at: Date()) else {
      stopTrackpad()
      return
    }
    TrackpadPulse.play()
  }

  private func stopTrackpad() {
    pulseWindowTask?.cancel()
    pulseWindowTask = nil
    trackpad.stop()
  }

  /// Debug: the trackpad watch runs (a muted alarm waits, within its pulse window).
  var trackpadWatching: Bool { trackpad.running }

  /// The user saw the alarm (opened the notch, clicked the timer) or acted on the timer.
  func acknowledgeTimerAlarm() {
    guard timerAlarm != nil else { return }
    timerAlarm = nil
    timerAlarmCalm = false
    calmTask?.cancel()
    stopTrackpad()
  }

  /// The notch grows down with the time inside on screen `g`: the style "under the notch", or
  /// a screen without a menu bar (full screen), where an ear beside the notch has no room.
  func timerPill(on g: NotchGeometry) -> Bool {
    timerShowing && (settings.timerStyle == .below || g.bandHeight <= 0)
  }

  /// Width of the timer's ear beside the notch on screen `g` (the style "beside"); 0 when it
  /// does not show there.
  func timerEar(on g: NotchGeometry, at now: Date = Date()) -> CGFloat {
    guard timerShowing, settings.timerStyle == .beside, g.bandHeight > 0 else { return 0 }
    return TimerEar.width(remaining: earSeconds(at: now))
  }

  /// Width of the Pomodoro round's ear ("2/4") left of the notch on screen `g`, the mirror of
  /// the timer's ear on the right; 0 when it does not show. It shows only with a Pomodoro
  /// running and the timer's ear out, not while Spotify's cover has that side
  /// (`spotifyLeft`), and only when the front app's menu titles end short of it: it must never
  /// cover a menu (docs/adr/0001; unknown menus count as reaching it). `reach`: how far
  /// something already sits left of the notch (the left wing's mark in peek).
  func roundEar(on g: NotchGeometry, reach: CGFloat = 0, spotifyLeft: Bool) -> CGFloat {
    guard let p = pomodoro, !spotifyLeft, timerEar(on: g) > 0, let menus = desktop.menuReach
    else { return 0 }
    // As wide as the timer's ear, so the two sit symmetric around the notch.
    let w = max(RoundEar.width(text: Self.roundText(p)), timerEar(on: g))
    let room = (g.screenFrame.width - g.notchWidth) / 2 - reach - w
    return menus + RoundEar.clearance <= room ? w : 0
  }

  /// "2/4": the focus block being worked on or next up, of the set.
  static func roundText(_ p: Pomodoro) -> String { "\(p.round)/\(p.roundsBeforeLong)" }

  static let draftRange = 1...180

  /// "Custom duration…": the tile opens with a − / + chooser at the last duration.
  func beginTimerDraft() {
    timerDraft = settings.timerMinutes
  }

  /// One − / + step: 1 min under 10, 5 min above.
  func adjustTimerDraft(up: Bool) {
    guard let d = timerDraft else { return }
    let step = (up ? d >= 10 : d > 10) ? 5 : 1
    let next = up ? d + step : d - step
    timerDraft = min(Self.draftRange.upperBound, max(Self.draftRange.lowerBound, next))
  }

  func startTimerDraft() {
    guard let d = timerDraft else { return }
    timerDraft = nil
    startTimer(minutes: d)
  }

  /// Starts a Pomodoro cycle at its first focus block: `layout` (a pick in the ⌃⌥P chooser or
  /// the ⏲ menu, for this cycle only), or the Settings layout.
  func startPomodoro(_ layout: PomodoroLayout? = nil) {
    acknowledgeTimerAlarm()
    var p = (layout ?? settings.pomoLayout).pomodoro
    p.reset()
    pomodoro = p
    run(minutes: p.minutes(.focus))
  }

  /// Pomodoro waiting between phases (a break ended): starts the next focus block.
  func startNextPhase() {
    acknowledgeTimerAlarm()
    guard let p = pomodoro else { return }
    run(minutes: p.minutes(p.phase))
  }

  /// Starts a fresh timer of `minutes` (the band's timer menu); the tile appears with it.
  func startTimer(minutes: Int) {
    acknowledgeTimerAlarm()
    pomodoro = nil
    settings.timerMinutes = minutes
    run(minutes: minutes)
  }

  private func run(minutes: Int) {
    timerDraft = nil
    timerDoneShowing = false
    timerTask?.cancel()
    timer.reset()
    timer.duration = TimeInterval(minutes * 60)
    timer.toggle(at: Date())
    scheduleTimer()
  }

  /// Debug (`/debug/ui` `timer_end_soon`): the running block ends in a second, as if its time
  /// were up (the Pomodoro keeps its phase).
  func debugEndSoon() {
    guard timer.isRunning else { return }
    timerTask?.cancel()
    timer.reset()
    timer.duration = 1
    timer.toggle(at: Date())
    scheduleTimer()
  }

  /// Tile tap: pause / resume.
  func toggleTimer() {
    acknowledgeTimerAlarm()
    timer.toggle(at: Date())
    scheduleTimer()
  }

  func resetTimer() {
    acknowledgeTimerAlarm()
    timerDraft = nil
    timerDoneShowing = false
    pomodoro = nil
    timerTask?.cancel()
    timerTask = nil
    timer.reset()
    timer.duration = TimeInterval(settings.timerMinutes * 60)
  }

  private func scheduleTimer() {
    timerTask?.cancel()
    guard case .running(let end) = timer.state else { return }
    let minutes = Int(timer.duration / 60)
    timerTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
      guard !Task.isCancelled, let self, self.timer.settle(at: Date()) else { return }
      let muted = TimerAlarm.chimeMuted(
        mode: self.settings.mode, quietHours: self.settings.isQuiet())
      if !muted { self.settings.play("Glass") }
      self.raiseTimerAlarm(muted: muted)
      let id = "timer:\(Int(end.timeIntervalSince1970))"
      guard var p = self.pomodoro else {
        self.timerDoneShowing = true
        self.doneTask?.cancel()
        self.doneTask = Task { [weak self] in
          try? await Task.sleep(for: Self.doneLinger)
          guard !Task.isCancelled else { return }
          self?.timerDoneShowing = false
        }
        self.onNote?(
          ModuleNote(
            source: .timer, id: id, title: loc("Timer done"),
            subtitle: loc("\(minutes) min completed"), digits: "00:00",
            validUntil: Date().addingTimeInterval(600)))
        return
      }
      let next = p.advance()
      self.pomodoro = p
      if next.isBreak {
        // A break starts by itself; the next focus waits for the user.
        self.onNote?(
          ModuleNote(
            source: .timer, id: id, title: loc("Focus done · break"),
            subtitle: next == .longBreak
              ? loc("\(p.minutes(next)) min long break started")
              : loc("\(p.minutes(next)) min break started"),
            digits: String(format: "%02d:00", p.minutes(next)),
            validUntil: Date().addingTimeInterval(600)))
        self.run(minutes: p.minutes(next))
      } else {
        self.onNote?(
          ModuleNote(
            source: .timer, id: id, title: loc("Break done"),
            subtitle: loc("Focus \(p.round)/\(p.roundsBeforeLong) is ready: open the notch to start it"),
            digits: "00:00", validUntil: Date().addingTimeInterval(600)))
      }
    }
  }

  // MARK: - Shelf

  private func shelfNote(_ item: ShelfItem) {
    guard case .image(_, _, let w, let h) = item.kind else { return }
    onNote?(
      ModuleNote(
        source: .shelf, id: "shelf:\(item.id)", title: loc("Added to the shelf"),
        subtitle: loc("Image · \(String(w))×\(String(h))"), validUntil: Date().addingTimeInterval(10)))
  }

  // MARK: - VPN

  /// A VPN moment that plays (Normal only; `VPNMonitor` drops the others). A failure also
  /// gets a wing note, after the shake has had its time; it is dropped when the failure is
  /// already over by then, and by the controller while the panel is open or outside Normal.
  /// No sound for any VPN moment.
  private func vpnMoment(_ moment: VPNMoment) {
    guard let note = moment.note(at: Date()) else { return }
    vpnNoteTask?.cancel()
    vpnNoteTask = Task { [weak self] in
      try? await Task.sleep(for: Self.vpnNoteDelay)
      guard !Task.isCancelled, let self, case .failed = self.vpn.status.phase else { return }
      self.onNote?(note)
    }
  }

  @ObservationIgnored private var vpnNoteTask: Task<Void, Never>?
  /// The failed shake runs first; its wing note follows.
  static let vpnNoteDelay: Duration = .milliseconds(700)

  // MARK: - Battery

  private func batteryNote(_ event: BatteryEdges.Event, reading: PowerReading, toFull: Int?) {
    let now = Date()
    switch event {
    case .pluggedIn(let p):
      var sub = loc("\(p)%")
      if p >= 100 {
        sub += loc(" · full")
      } else if let m = toFull {
        let left = m >= 60 ? loc("\(m / 60) h \(m % 60) min") : loc("\(m) min")
        sub += loc(" · full in \(left)")
      }
      onNote?(
        ModuleNote(
          source: .battery, id: "ac:\(Int(now.timeIntervalSince1970))",
          title: reading.charging || p < 100 ? loc("Charging") : loc("Power connected"), subtitle: sub,
          level: Double(p) / 100, validUntil: now.addingTimeInterval(10)))
    case .low(let p):
      onNote?(
        ModuleNote(
          source: .battery, id: "low:\(Int(now.timeIntervalSince1970))", title: loc("Battery low"),
          subtitle: loc("\(p)% · plug in the charger"), level: Double(p) / 100,
          validUntil: now.addingTimeInterval(120)))
    }
  }
}

/// IOKit power-source notifications on the main run loop. Fires `onEvent` on edges only
/// (see `BatteryEdges`). Macs without a battery never produce a reading.
@MainActor
final class BatteryMonitor {
  private var source: CFRunLoopSource?
  private var edges = BatteryEdges()
  private let onEvent: @MainActor (BatteryEdges.Event, PowerReading, Int?) -> Void

  init(onEvent: @escaping @MainActor (BatteryEdges.Event, PowerReading, Int?) -> Void) {
    self.onEvent = onEvent
  }

  func start() {
    guard source == nil else { return }
    let context = Unmanaged.passUnretained(self).toOpaque()
    guard
      let src = IOPSNotificationCreateRunLoopSource(
        { context in
          guard let context else { return }
          let monitor = Unmanaged<BatteryMonitor>.fromOpaque(context).takeUnretainedValue()
          // The source is on the main run loop.
          MainActor.assumeIsolated { monitor.read() }
        }, context)?.takeRetainedValue()
    else { return }
    CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
    source = src
    // Prime the edge detector with the current state (no note at launch).
    if let r = Self.current() { _ = edges.update(r.reading) }
  }

  /// Must run before the monitor goes away (the callback holds it unretained).
  func stop() {
    if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode) }
    source = nil
  }

  private func read() {
    guard let r = Self.current(), let event = edges.update(r.reading) else { return }
    onEvent(event, r.reading, r.toFull)
  }

  /// The internal battery's state and minutes to a full charge (nil while unknown).
  static func current() -> (reading: PowerReading, toFull: Int?)? {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
      let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
    else { return nil }
    for ps in list {
      guard
        let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue()
          as? [String: Any],
        d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
      else { continue }
      let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0
      let max = d[kIOPSMaxCapacityKey] as? Int ?? 100
      let reading = PowerReading(
        onAC: d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue,
        charging: d[kIOPSIsChargingKey] as? Bool ?? false,
        percent: max > 0 ? cur * 100 / max : cur)
      let toFull = (d[kIOPSTimeToFullChargeKey] as? Int).flatMap { $0 > 0 ? $0 : nil }
      return (reading, toFull)
    }
    return nil
  }
}
