import ClaudeNotchCore
import SwiftUI

/// Module tiles under the session rows (expanded panel). Empty, zero height, when no module
/// has anything to show.
struct ModuleStrip: View {
  let modules: ModuleCenter
  let settings: NotchSettings
  let ui: NotchUIState

  private var showCalendar: Bool {
    settings.calendarEnabled && (modules.nextEvent != nil || modules.calendarAccess == .denied)
  }

  /// The timer tile exists only while a timer was set (running, paused or just finished).
  private var showTimer: Bool {
    guard settings.timerEnabled else { return false }
    if case .idle = modules.timer.state { return modules.timerDraft != nil }
    return true
  }

  private var showSpotify: Bool { settings.spotifyEnabled && modules.spotify.nowPlaying != nil }
  private var showShelf: Bool {
    settings.shelfEnabled && !(modules.shelf.shelf.items.isEmpty && modules.shelf.pinned.isEmpty)
  }

  var body: some View {
    if showCalendar || showTimer || showSpotify || showShelf {
      VStack(spacing: 8) {
        if showShelf { ShelfRow(shelf: modules.shelf, ui: ui) }
        if showSpotify { SpotifyTile(spotify: modules.spotify) }
        if showCalendar || showTimer {
          HStack(spacing: 8) {
            if showCalendar { CalendarTile(modules: modules) }
            if showTimer { TimerTile(modules: modules) }
          }
        }
      }
      .notchEnter(6)
    }
  }
}

/// Band button (idle timer only): pick a duration, the timer starts and its tile appears.
struct TimerStartMenu: View {
  let modules: ModuleCenter
  let settings: NotchSettings
  @State private var hover = false

  var body: some View {
    Menu {
      ForEach(NotchSettings.timerChoices, id: \.self) { m in
        Button("\(m) min") { modules.startTimer(minutes: m) }
      }
      Divider()
      Button("Custom duration…") { modules.beginTimerDraft() }
      // The same layouts as the ⌃⌥P chooser, the Settings one marked.
      Section("Pomodoro") {
        ForEach(PomodoroChooser.rows(default: settings.pomoLayout)) { row in
          Button(Self.title(row)) { modules.startPomodoro(row.layout) }
        }
      }
    } label: {
      Image(systemName: "timer")
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(hover ? NotchTheme.bandInk : NotchTheme.bandSecondary)
        .frame(width: 24, height: 24)
        .background(Circle().fill(.white.opacity(hover ? 0.12 : 0)))
        .contentShape(Rectangle())
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .onHover { hover = $0 }
    .help("Set a timer")
    .accessibilityLabel("Set a timer")
  }

  /// "Ultradian · 90 / 20 · default".
  static func title(_ row: PomodoroChooser.Row) -> String {
    let base = "\(row.name.title) · \(row.layout.focus) / \(row.layout.short)"
    return row.isDefault ? base + " · " + loc("default") : base
  }
}

/// The shared tile frame: label, dot-matrix value, one line, a glow in the module colour.
struct ModuleTile<Value: View, Sub: View>: View {
  let label: String
  let tint: Color
  @ViewBuilder let value: Value
  @ViewBuilder let sub: Sub
  @State private var hover = false
  @Environment(\.notchTheme) private var theme

  static var height: CGFloat { 74 }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    VStack(alignment: .leading, spacing: 5) {
      Text(label)
        .font(.system(size: 9.5, weight: .semibold))
        .tracking(0.6)
        .foregroundStyle(theme.tertiary)
      value
      sub
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 11)
    .padding(.vertical, 9)
    .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height, alignment: .leading)
    .background(
      shape.fill(theme.raised).overlay(CornerGlow(color: tint, strength: 0.4, radius: 140))
        .clipShape(shape))
    .overlay(shape.fill(hover ? Color.white.opacity(0.05) : .clear).allowsHitTesting(false))
    .overlay(shape.strokeBorder(theme.hairline, lineWidth: 0.5))
    .contentShape(shape)
    .onHover { hover = $0 }
  }
}

struct CalendarTile: View {
  let modules: ModuleCenter
  @Environment(\.notchTheme) private var theme

  static let tint = Color(hex: 0x8FA6FF)

  var body: some View {
    Group {
      if modules.calendarAccess == .denied {
        ModuleTile(label: loc("CALENDAR"), tint: theme.needs) {
          Text("No access").font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.ink)
        } sub: {
          Text("Turn it on in System Settings").font(.system(size: 10.5)).foregroundStyle(theme.tertiary)
        }
      } else if let event = modules.nextEvent {
        // Minutes to go change once a minute; the tile is only alive while the panel is open.
        TimelineView(.periodic(from: .now, by: 30)) { context in
          let now = context.date
          let running = event.start <= now
          let until = CalendarReminder.untilText(event, now: now)
          ModuleTile(label: running ? loc("CALENDAR · NOW") : loc("CALENDAR"), tint: Self.tint) {
            HStack(alignment: .lastTextBaseline, spacing: 3) {
              if running {
                Text(loc("until \(ModuleCenter.clock(event.end))"))
                  .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Self.tint)
              } else {
                DotMatrixText(text: until.digits, color: Self.tint, pitch: 2.2)
                Text(loc("\(until.unit) to go")).font(.system(size: 10, weight: .semibold))
                  .foregroundStyle(Self.tint.opacity(0.85))
              }
            }
          } sub: {
            HStack(spacing: 6) {
              Text("\(ModuleCenter.clock(event.start)) · \(event.title)")
                .font(.system(size: 10.5)).foregroundStyle(theme.secondary).lineLimit(1)
              // The meeting link from 15 min before until it ends.
              if let link = event.joinURL, running || event.start.timeIntervalSince(now) <= 900 {
                Spacer(minLength: 0)
                SmallButton(title: loc("Join"), style: .primary) { NSWorkspace.shared.open(link) }
                  .help(link.host ?? link.absoluteString)
              }
            }
          }
        }
      }
    }
    .onTapGesture { modules.openCalendar() }
    .help("Open Calendar")
  }
}

struct TimerTile: View {
  let modules: ModuleCenter
  @Environment(\.notchTheme) private var theme

  private var timer: FocusTimer { modules.timer }

  var body: some View {
    Group {
      if let draft = modules.timerDraft {
        draftTile(draft)
      } else if timer.isRunning {
        TimelineView(.periodic(from: .now, by: 1)) { context in tile(at: context.date) }
          .onTapGesture { modules.toggleTimer() }
      } else {
        tile(at: Date())
          .onTapGesture {
            if case .finished = timer.state {
              if modules.pomodoro != nil { modules.startNextPhase() } else { modules.resetTimer() }
            } else {
              modules.toggleTimer()
            }
          }
      }
    }
    .overlay(alignment: .topTrailing) {
      Button { modules.resetTimer() } label: {
        Image(systemName: "xmark")
          .font(.system(size: 9, weight: .bold))
          .foregroundStyle(theme.secondary)
          .frame(width: 20, height: 20)
          .background(Circle().fill(Color.white.opacity(0.08)))
          .contentShape(Circle())
      }
      .buttonStyle(.plain)
      .padding(6)
      .help("Close the timer")
      .accessibilityLabel("Close the timer")
    }
  }

  /// "Custom duration…": − minutes + and Start.
  private func draftTile(_ minutes: Int) -> some View {
    let tint = theme.working
    return ModuleTile(label: loc("TIMER · DURATION"), tint: tint) {
      HStack(alignment: .center, spacing: 8) {
        stepButton("minus", up: false, enabled: minutes > ModuleCenter.draftRange.lowerBound)
        HStack(alignment: .lastTextBaseline, spacing: 3) {
          DotMatrixText(text: "\(minutes)", color: tint, pitch: 2.2)
          Text("min").font(.system(size: 10, weight: .semibold)).foregroundStyle(tint.opacity(0.85))
        }
        .frame(minWidth: 44)
        stepButton("plus", up: true, enabled: minutes < ModuleCenter.draftRange.upperBound)
        Button { modules.startTimerDraft() } label: {
          Text("Start")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(theme.primaryText)
            .padding(.horizontal, 10)
            .frame(height: 22)
            .background(Capsule().fill(theme.primaryFill))
        }
        .buttonStyle(.plain)
      }
    } sub: {
      Text("1–180 min").font(.system(size: 10.5)).foregroundStyle(theme.tertiary)
    }
  }

  private func stepButton(_ icon: String, up: Bool, enabled: Bool) -> some View {
    Button { modules.adjustTimerDraft(up: up) } label: {
      Image(systemName: icon)
        .font(.system(size: 10, weight: .bold))
        .foregroundStyle(theme.ink)
        .frame(width: 22, height: 22)
        .background(Circle().fill(Color.white.opacity(0.1)))
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .opacity(enabled ? 1 : 0.35)
    .disabled(!enabled)
    .accessibilityLabel(up ? "Longer" : "Shorter")
  }

  private func tile(at now: Date) -> some View {
    let remaining = timer.remaining(at: now)
    let pomo = modules.pomodoro
    let onBreak = pomo?.phase.isBreak == true
    let tint = onBreak ? theme.done : theme.working
    let name: String = {
      guard let p = pomo else { return loc("TIMER") }
      switch p.phase {
      case .focus: return loc("POMODORO · FOCUS \(p.round)/\(p.roundsBeforeLong)")
      case .shortBreak: return loc("POMODORO · BREAK")
      case .longBreak: return loc("POMODORO · LONG BREAK")
      }
    }()
    let (label, line): (String, String) = {
      switch timer.state {
      case .idle: return (name, "")
      case .running: return (name, loc("Click to pause"))
      case .paused: return (name + loc(" · PAUSED"), loc("Click to resume"))
      case .finished:
        if let p = pomo {
          return (name, loc("Click to start focus \(p.round)/\(p.roundsBeforeLong)"))
        }
        return (name + loc(" · DONE"), loc("Click to close"))
      }
    }()
    return ModuleTile(label: label, tint: timer.isRunning ? tint : tint.opacity(0.5)) {
      HStack(alignment: .center, spacing: 8) {
        DotMatrixText(
          text: DotClock.countdown(remaining), color: timer.isRunning ? tint : tint.opacity(0.6),
          pitch: 2.2)
        TickArc(progress: timer.progress(at: now), count: 12)
          .stroke(tint, style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
          .background(
            TickArc(progress: 1, count: 12, track: true)
              .stroke(
                Color.white.opacity(0.14), style: StrokeStyle(lineWidth: 1.3, lineCap: .round)))
          .frame(width: 26, height: 13)
        if let p = pomo { RoundDots(done: p.completed, total: p.roundsBeforeLong, tint: tint) }
      }
    } sub: {
      Text(line).font(.system(size: 10.5)).foregroundStyle(theme.tertiary).lineLimit(1)
    }
  }
}

/// The notch grown down by `NotchMetrics.pillHeight` with the remaining time inside, while the
/// panel is closed and a timer runs (or is paused).
struct TimerPill: View {
  let modules: ModuleCenter
  @Environment(\.notchTheme) private var theme

  var body: some View {
    Group {
      if modules.timer.isRunning {
        TimelineView(.periodic(from: .now, by: 1)) { context in pill(at: context.date) }
      } else {
        pill(at: Date())
      }
    }
    .accessibilityElement()
    .accessibilityLabel("Timer")
  }

  private func pill(at now: Date) -> some View {
    let tint = TimerEar.tint(modules, theme: theme)
    let shape = UnevenRoundedRectangle(
      bottomLeadingRadius: 11, bottomTrailingRadius: 11, style: .continuous)
    return HStack(spacing: 5) {
      Image(systemName: TimerEar.symbol(modules))
        .font(.system(size: 9, weight: .bold))
        .foregroundStyle(tint)
        .contentTransition(.symbolEffect(.replace))
      DotMatrixText(
        text: DotClock.countdown(modules.earSeconds(at: now)), color: tint, pitch: 1.7)
    }
    .modifier(EarDip(running: modules.timer.isRunning, anchor: .center))
    .padding(.top, NotchMetrics.pillOverlap)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    // The notch growing down: straight sides, rounded bottom.
    .modifier(
        AlarmBeacon(active: modules.timerAlarm != nil, calm: modules.timerAlarmCalm, shape: shape))
  }
}

/// The running (or paused) timer while the panel is closed, in the style "beside the notch":
/// a small black ear on the right of the notch at menu-bar height, fused to it like Spotify's
/// ears, with the time inside. Nothing drops below the menu bar, so a browser's tabs under it
/// stay in sight and clickable. The right side, because app menus run in from the left.
struct TimerEar: View {
  let modules: ModuleCenter
  let height: CGFloat
  @Environment(\.notchTheme) private var theme

  static let pitch: CGFloat = 2.0
  /// The time while focusing (or on a plain timer): near-white, readable on the black ear at
  /// a glance. The status "working" colour is a dim grey in the default theme; breaks keep
  /// the "done" colour.
  static let focusTint = Color.white.opacity(0.92)
  static let icon: CGFloat = 10
  static let gap: CGFloat = 4
  /// Inner padding at the ear's outer end and next to the notch.
  static let padding: CGFloat = 8

  /// The visible ear's width for this remaining time ("24:59" or "1:59:59").
  static func width(remaining: TimeInterval) -> CGFloat {
    (DotMatrixText.width(DotClock.countdown(remaining), pitch: pitch) + icon + gap + padding * 2)
      .rounded(.up)
  }

  var body: some View {
    Group {
      if modules.timer.isRunning {
        TimelineView(.periodic(from: .now, by: 1)) { context in ear(at: context.date) }
      } else {
        ear(at: Date())
      }
    }
    .accessibilityElement()
    .accessibilityLabel(label)
  }

  private var label: String {
    if modules.pomodoroWaiting, let p = modules.pomodoro {
      return loc("Focus \(p.round)/\(p.roundsBeforeLong) is ready: open the notch to start it")
    }
    return loc("Timer: \(DotClock.countdown(modules.timer.remaining(at: Date()))) left")
  }

  /// Tint of the ears: white while focusing (or a plain timer), the "done" colour on a break
  /// and when a plain timer has ended; half as bright while paused or waiting.
  static func tint(_ modules: ModuleCenter, theme: NotchTheme) -> Color {
    // A waiting alarm: dark digits on the violet ear.
    if modules.timerAlarm != nil { return NotchTheme.alarmInk }
    let ended: Bool = {
      if case .finished = modules.timer.state { return modules.pomodoro == nil }
      return false
    }()
    let base = modules.pomodoro?.phase.isBreak == true || ended ? theme.done : focusTint
    return modules.timer.isRunning || ended ? base : base.opacity(0.55)
  }

  private var symbol: String { Self.symbol(modules) }

  /// The ear's icon: running, paused, a Pomodoro waiting for its next block (play), a plain
  /// timer that ended (check).
  static func symbol(_ modules: ModuleCenter) -> String {
    switch modules.timer.state {
    case .running: return "timer"
    case .paused: return "pause.fill"
    case .finished: return modules.pomodoro != nil ? "play.fill" : "checkmark"
    case .idle: return "timer"
    }
  }

  private func ear(at now: Date) -> some View {
    let tint = Self.tint(modules, theme: theme)
    let seconds = modules.earSeconds(at: now)
    let shape = UnevenRoundedRectangle(bottomTrailingRadius: 9, style: .continuous)
    return HStack(spacing: Self.gap) {
      Image(systemName: symbol)
        .font(.system(size: 9, weight: .bold))
        .foregroundStyle(tint)
        .contentTransition(.symbolEffect(.replace))
        .frame(width: Self.icon)
      DotMatrixText(text: DotClock.countdown(seconds), color: tint, pitch: Self.pitch)
    }
    .modifier(EarDip(running: modules.timer.isRunning, anchor: .leading))
    .frame(width: Self.width(remaining: seconds), height: height)
    // The part under the notch covers its rounded corner, so no gap shows where they meet.
    .padding(.leading, SpotifyEars.overlap)
    .modifier(
        AlarmBeacon(active: modules.timerAlarm != nil, calm: modules.timerAlarmCalm, shape: shape))
    .contentShape(Rectangle())
  }
}

/// The Pomodoro round ("2/4") left of the notch: the timer's ear mirrored, so the pair sits
/// balanced around the notch (`ModuleCenter.roundEar` says when it has room).
struct RoundEar: View {
  let modules: ModuleCenter
  /// The visible ear's width (`ModuleCenter.roundEar`: the timer's ear's, mirrored).
  let width: CGFloat
  let height: CGFloat
  @Environment(\.notchTheme) private var theme

  /// Gap kept between the last menu title and the ear.
  static let clearance: CGFloat = 8

  static func width(text: String) -> CGFloat {
    (DotMatrixText.width(text, pitch: TimerEar.pitch) + TimerEar.padding * 2).rounded(.up)
  }

  var body: some View {
    let text = modules.pomodoro.map(ModuleCenter.roundText) ?? ""
    let tint = TimerEar.tint(modules, theme: theme)
    let shape = UnevenRoundedRectangle(bottomLeadingRadius: 9, style: .continuous)
    DotMatrixText(text: text, color: tint, pitch: TimerEar.pitch)
      .modifier(EarDip(running: modules.timer.isRunning, anchor: .trailing))
      .frame(width: max(width, Self.width(text: text)), height: height)
      // The part under the notch covers its rounded corner, so no gap shows where they meet.
      .padding(.trailing, SpotifyEars.overlap)
      .modifier(
        AlarmBeacon(active: modules.timerAlarm != nil, calm: modules.timerAlarmCalm, shape: shape))
      .contentShape(Rectangle())
      .accessibilityElement()
      .accessibilityLabel(loc("Pomodoro round \(text)"))
  }
}

/// Pause / resume: the ear's content dips and comes back (a press-like acknowledgement of the
/// change, about a quarter second; the icon swaps at the same time). No movement with Reduce
/// Motion: the icon swap and the dimming say it.
private struct EarDip: ViewModifier {
  let running: Bool
  /// The notch side: the content shrinks toward the notch.
  let anchor: UnitPoint
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    content.keyframeAnimator(initialValue: 1.0, trigger: running) { view, scale in
      view.scaleEffect(reduceMotion ? 1 : scale, anchor: anchor)
    } keyframes: { _ in
      CubicKeyframe(0.84, duration: 0.09)
      SpringKeyframe(1.0, duration: 0.24, spring: .init(response: 0.24, dampingRatio: 0.7))
    }
  }
}

/// A timer alarm waits (a phase ended and was not seen yet, `ModuleCenter.timerAlarm`): the ear
/// is violet, a colour no other signal in the notch uses, and a soft violet glow breathes
/// around it (0.8 s each way, ease-in-out) until the user opens the notch, clicks the timer or
/// starts the next phase. Calm enough for a quiet room, distinct at a glance from the amber
/// "needs you", the blue "done" and the red "error". Reduce Motion, or `calm` (the alarm has
/// waited `TimerAlarm.pulseWindow`): a steady glow, no animation. Otherwise the ear is black
/// (fused to the notch).
private struct AlarmBeacon<S: Shape>: ViewModifier {
  let active: Bool
  let calm: Bool
  let shape: S
  @State private var bright = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    content
      .background(shape.fill(active ? NotchTheme.alarm : Color.black))
      .shadow(
        color: active ? NotchTheme.alarm.opacity(bright ? 0.75 : 0.25) : .clear,
        radius: bright ? 9 : 4, y: 2)
      .onChange(of: active, initial: true) { _, on in update(on) }
      .onChange(of: reduceMotion) { _, _ in update(active) }
      .onChange(of: calm) { _, _ in update(active) }
  }

  private func update(_ on: Bool) {
    // A new transaction without animation stops the repeating one.
    var still = Transaction()
    still.disablesAnimations = true
    let steady = reduceMotion || calm
    withTransaction(still) { bright = on && steady }
    guard on, !steady else { return }
    withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { bright = true }
  }
}

/// Spotify while playing and the panel is closed, fused to the notch (each ear starts inside
/// it, so no gap shows). Full: a black ear on each side, the cover left, a waveform right.
/// Tucked (an app in front whose menu might reach the notch): the black ears fold away and the
/// cover and the waveform slide behind the notch with a slight tilt, only their edge peeking
/// out. The change runs one spring; nothing animates while the ears just sit there.
struct SpotifyEars: View {
  let spotify: SpotifyModule
  let full: Bool
  let notchWidth: CGFloat
  let height: CGFloat
  /// The right ear (the waveform) shows; false while the timer's ear has that side.
  var trailing = true
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  static let green = Color(hex: 0x1ED760)
  /// How far each ear reaches into the notch (covers its rounded corner).
  static let overlap: CGFloat = 10
  static let glyph: CGFloat = 20
  /// Tucked: the glyph's centre sits this far inside the notch, tilted by `tilt`.
  static let tuckInside: CGFloat = 3
  static let tilt: Double = 14

  var body: some View {
    let w = NotchMetrics.earWidth
    HStack(spacing: 0) {
      side(leading: true, width: w)
      Color.clear.frame(width: notchWidth - Self.overlap * 2)
      side(leading: false, width: w).opacity(trailing ? 1 : 0)
    }
    .frame(height: height)
    .animation(
      reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.42, dampingFraction: 0.86),
      value: full)
    .accessibilityElement()
    .accessibilityLabel(
      spotify.nowPlaying.map { "Spotify: \($0.title), \($0.artist)" } ?? "Spotify")
  }

  /// One ear in a box that spans the full ear plus its part under the notch.
  private func side(leading: Bool, width w: CGFloat) -> some View {
    let box = w + Self.overlap
    let black = UnevenRoundedRectangle(
      bottomLeadingRadius: leading ? 9 : 0, bottomTrailingRadius: leading ? 0 : 9,
      style: .continuous)
    // Glyph centre from the box's notch-side edge: mid-ear when full, inside the notch tucked.
    let fullCentre = Self.overlap + w / 2
    let tuckCentre = Self.overlap - Self.tuckInside
    let shift = full ? 0 : (fullCentre - tuckCentre) * (leading ? 1 : -1)
    return ZStack(alignment: leading ? .trailing : .leading) {
      black.fill(Color.black)
        .frame(width: full ? box : Self.overlap)
      glyph(leading: leading)
        .rotationEffect(.degrees(full ? 0 : (leading ? -Self.tilt : Self.tilt)))
        .opacity(full ? 1 : 0.9)
        .frame(width: box - Self.overlap, height: height)
        .padding(leading ? .trailing : .leading, Self.overlap)
        .offset(x: shift)
        .padding(.top, 1)
    }
    .frame(width: box, alignment: leading ? .trailing : .leading)
    .contentShape(Rectangle())
  }

  @ViewBuilder
  private func glyph(leading: Bool) -> some View {
    if leading {
      SpotifyArt(image: spotify.artwork, size: Self.glyph, radius: 5)
    } else {
      Image(systemName: "waveform")
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(Self.green)
        .frame(width: Self.glyph, height: Self.glyph)
    }
  }
}

/// The cover, or a note glyph while it loads.
struct SpotifyArt: View {
  let image: NSImage?
  let size: CGFloat
  let radius: CGFloat

  var body: some View {
    Group {
      if let image {
        Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
      } else {
        ZStack {
          Color.white.opacity(0.1)
          Image(systemName: "music.note")
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(SpotifyEars.green)
        }
      }
    }
    .frame(width: size, height: size)
    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
  }
}

/// Panel row: cover, title and artist, elapsed / total with a seekable bar, ⏮ ⏯ ⏭.
struct SpotifyTile: View {
  let spotify: SpotifyModule
  @Environment(\.notchTheme) private var theme

  var body: some View {
    if let now = spotify.nowPlaying {
      Group {
        if now.isPlaying {
          TimelineView(.periodic(from: .now, by: 1)) { context in tile(now, at: context.date) }
        } else {
          tile(now, at: Date())
        }
      }
    }
  }

  private func tile(_ now: NowPlaying, at t: Date) -> some View {
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    let pos = now.position(at: t)
    let green = SpotifyEars.green
    return HStack(spacing: 11) {
      SpotifyArt(image: spotify.artwork, size: 48, radius: 8)
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 6) {
          Text(now.title.isEmpty ? "Spotify" : now.title)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(theme.ink)
            .lineLimit(1)
          Text(now.artist)
            .font(.system(size: 11))
            .foregroundStyle(theme.tertiary)
            .lineLimit(1)
        }
        HStack(spacing: 8) {
          Text(NowPlaying.clock(pos))
            .font(.system(size: 10, weight: .medium)).monospacedDigit()
            .foregroundStyle(theme.secondary)
          SeekBar(fraction: now.duration > 0 ? pos / now.duration : 0, tint: green) { f in
            spotify.seek(to: f * now.duration)
          }
          Text(NowPlaying.clock(now.duration))
            .font(.system(size: 10, weight: .medium)).monospacedDigit()
            .foregroundStyle(theme.tertiary)
        }
      }
      HStack(spacing: 4) {
        control("backward.fill", label: loc("Previous track"), action: spotify.previous)
        control(
          now.isPlaying ? "pause.fill" : "play.fill", label: now.isPlaying ? loc("Pause") : loc("Play"),
          big: true, action: spotify.playPause)
        control("forward.fill", label: loc("Next track"), action: spotify.next)
      }
    }
    .padding(.horizontal, 11)
    .frame(height: ModuleTile<EmptyView, EmptyView>.height)
    .background(
      shape.fill(theme.raised).overlay(CornerGlow(color: green, strength: 0.3, radius: 160))
        .clipShape(shape))
    .overlay(shape.strokeBorder(theme.hairline, lineWidth: 0.5))
  }

  private func control(
    _ icon: String, label: String, big: Bool = false, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: icon)
        .font(.system(size: big ? 13 : 10.5, weight: .bold))
        .foregroundStyle(big ? Color.black : theme.ink)
        .frame(width: big ? 30 : 26, height: big ? 30 : 26)
        .background(Circle().fill(big ? Color.white : Color.white.opacity(0.08)))
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .help(label)
    .accessibilityLabel(label)
  }
}

/// Thin progress bar; a click jumps there.
struct SeekBar: View {
  let fraction: Double
  let tint: Color
  let seek: (Double) -> Void

  var body: some View {
    GeometryReader { geo in
      ZStack(alignment: .leading) {
        Capsule().fill(Color.white.opacity(0.14))
        Capsule().fill(tint).frame(width: geo.size.width * min(1, max(0, fraction)))
      }
      .frame(height: 3)
      .frame(maxHeight: .infinity)
      .contentShape(Rectangle())
      .onTapGesture { p in seek(min(1, max(0, p.x / max(1, geo.size.width)))) }
    }
    .frame(height: 14)
    .accessibilityElement()
    .accessibilityLabel("Track position")
  }
}

// MARK: - Shelf

/// The shelf in the panel: up to 6 chips, newest first. Click copies back to the clipboard
/// (an image as PNG: ⌃V pastes it into Claude Code); drag one out into a terminal or an app;
/// × removes it. Buttons only: a right click in the panel opens the app menu.
struct ShelfRow: View {
  let shelf: ShelfModule
  /// Folded to one line until clicked (`ui.shelfOpen`): the shelf is used now and then, and its
  /// chips took about 90 pt of every panel. It folds again whenever the panel closes.
  let ui: NotchUIState
  private var open: Bool { ui.shelfOpen }
  @Environment(\.notchTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  static let chipHeight: CGFloat = 58

  private var count: Int { shelf.pinned.count + shelf.shelf.items.count }

  private func toggle() {
    // An occasional open / close of a section: strong ease-out under 300 ms.
    withAnimation(reduceMotion ? nil : Motion.rowHide) { ui.shelfOpen.toggle() }
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        Image(systemName: "doc.on.clipboard")
          .font(.system(size: 9.5, weight: .semibold))
          .foregroundStyle(theme.tertiary)
        Text("SHELF")
          .font(.system(size: 9.5, weight: .semibold)).tracking(0.6)
          .foregroundStyle(theme.tertiary)
        Text(String(count))
          .font(.system(size: 9.5, weight: .semibold)).monospacedDigit()
          .foregroundStyle(theme.tertiary.opacity(0.8))
        if open {
          Text("click: copy · drag: drop")
            .font(.system(size: 9.5)).foregroundStyle(theme.tertiary.opacity(0.8))
            .transition(.opacity)
        }
        Spacer()
        if open {
          Button("Clear") { shelf.clear() }
            .help("Pinned items stay")
            .buttonStyle(.plain)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(theme.secondary)
            .transition(.opacity)
        }
        Image(systemName: "chevron.right")
          .font(.system(size: 9, weight: .semibold))
          .foregroundStyle(theme.tertiary)
          .rotationEffect(.degrees(open ? 90 : 0))
      }
      .frame(height: 14)
      // The whole line opens / folds the shelf ("Clear" keeps its own click).
      .contentShape(Rectangle())
      .onTapGesture { toggle() }
      .accessibilityElement(children: .combine)
      .accessibilityAddTraits(.isButton)
      .accessibilityLabel(open ? loc("Hide the shelf") : loc("Show the shelf"))
      .accessibilityAction { toggle() }
      if open {
        ScrollView(.horizontal) {
          HStack(spacing: 6) {
            ForEach(shelf.pinned) { item in
              ShelfChip(item: item, shelf: shelf)
            }
            if !shelf.pinned.isEmpty && !shelf.shelf.items.isEmpty {
              Rectangle().fill(Color.white.opacity(0.12)).frame(width: 1, height: 40)
            }
            ForEach(shelf.shelf.items) { item in
              ShelfChip(item: item, shelf: shelf)
            }
          }
        }
        .scrollIndicators(.never)
        .transition(.opacity)
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, open ? 8 : 6)
    .background(
      shape.fill(theme.raised)
        .overlay(CornerGlow(color: Color(hex: 0xC3A8FF), strength: open ? 0.28 : 0.12, radius: 160))
        .clipShape(shape))
    .overlay(shape.strokeBorder(theme.hairline, lineWidth: 0.5))
  }
}

struct ShelfChip: View {
  let item: ShelfItem
  let shelf: ShelfModule
  private var pinned: Bool { shelf.isPinned(item.id) }
  @State private var hover = false
  @Environment(\.notchTheme) private var theme

  private static let width: CGFloat = 86

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
    content
      .frame(width: Self.width, height: ShelfRow.chipHeight)
      .background(shape.fill(Color.white.opacity(hover ? 0.1 : 0.06)))
      .clipShape(shape)
      .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
      .overlay {
        if shelf.copiedID == item.id {
          shape.fill(Color.black.opacity(0.65))
            .overlay(
              Label("Copied", systemImage: "checkmark")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(theme.done))
            .transition(.opacity)
        }
      }
      .overlay(alignment: .topTrailing) {
        if hover {
          HStack(spacing: 3) {
            Button { shelf.togglePin(item) } label: {
              Image(systemName: pinned ? "pin.slash.fill" : "pin.fill")
                .font(.system(size: 7.5, weight: .bold))
                .foregroundStyle(theme.ink)
                .frame(width: 16, height: 16)
                .background(Circle().fill(Color.black.opacity(0.7)))
            }
            .buttonStyle(.plain)
            .help(pinned ? "Unpin" : "Pin (does not count toward the shelf’s limit of 6)")
            .accessibilityLabel(pinned ? "Unpin" : "Pin")
            if !pinned {
              Button { shelf.remove(item.id) } label: {
                Image(systemName: "xmark")
                  .font(.system(size: 7.5, weight: .bold))
                  .foregroundStyle(theme.ink)
                  .frame(width: 16, height: 16)
                  .background(Circle().fill(Color.black.opacity(0.7)))
              }
              .buttonStyle(.plain)
              .accessibilityLabel("Remove from shelf")
            }
          }
          .padding(3)
        }
      }
      .overlay(alignment: .topLeading) {
        if pinned && !hover {
          Image(systemName: "pin.fill")
            .font(.system(size: 7, weight: .bold))
            .foregroundStyle(Color(hex: 0xC3A8FF))
            .padding(5)
            .accessibilityHidden(true)
        }
      }
      .contentShape(shape)
      .onHover { hover = $0 }
      .onTapGesture { shelf.copy(item) }
      .onDrag {
        shelf.draggingID = item.id
        return shelf.provider(for: item)
      }
      .animation(.easeOut(duration: 0.15), value: shelf.copiedID)
      .help(help)
  }

  @ViewBuilder
  private var content: some View {
    switch item.kind {
    case .text(let s):
      Text(s)
        .font(.system(size: 10))
        .foregroundStyle(theme.secondary)
        .lineLimit(4)
        .multilineTextAlignment(.leading)
        .padding(7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    case .image:
      if let p = shelf.previews[item.id] {
        Image(nsImage: p).resizable().aspectRatio(contentMode: .fill)
          .frame(width: Self.width, height: ShelfRow.chipHeight)
      } else {
        Image(systemName: "photo").foregroundStyle(theme.tertiary)
      }
    case .file(let u):
      VStack(spacing: 4) {
        Image(nsImage: NSWorkspace.shared.icon(forFile: u.path))
          .resizable().frame(width: 26, height: 26)
        Text(u.lastPathComponent)
          .font(.system(size: 9.5)).foregroundStyle(theme.secondary)
          .lineLimit(1).truncationMode(.middle)
          .padding(.horizontal, 5)
      }
    }
  }

  private var help: String {
    switch item.kind {
    case .text: return loc("Copy the text to the clipboard")
    case .image(_, _, let w, let h): return loc("Copy the image to the clipboard (\(String(w))×\(String(h)))")
    case .file(let u): return u.path
    }
  }
}

// MARK: - Weather

/// "☁︎ 14°" in the open panel's band.
struct BandWeather: View {
  let weather: WeatherNow

  var body: some View {
    let d = WeatherNow.describe(code: weather.code, isDay: weather.isDay)
    HStack(spacing: 5) {
      Image(systemName: d.symbol)
        .symbolRenderingMode(.multicolor)
        .font(.system(size: 11.5))
      DotMatrixText(text: weather.degrees, color: NotchTheme.bandInk, pitch: 1.75)
    }
    .help(d.text)
    .accessibilityElement()
    .accessibilityLabel("Weather: \(d.text), \(weather.degrees)")
  }
}

// MARK: - Claude plan usage

/// Plan usage in the open panel's band: a small ring and the percentage of the fuller window
/// (weekly, or the 5-hour one when Claude Code still reports it). Details in the tooltip.
struct BandUsage: View {
  let usage: PlanUsage
  @Environment(\.notchTheme) private var theme

  private var main: (label: String, window: PlanUsage.Window)? {
    guard let f = usage.fuller else { return nil }
    return (f.kind == .fiveHour ? loc("5 h") : loc("Week"), f.window)
  }

  var body: some View {
    if let (label, w) = main {
      let tint = w.percent >= 95 ? theme.error : w.percent >= 80 ? theme.needs : theme.working
      HStack(spacing: 5) {
        ZStack {
          Circle().stroke(Color.white.opacity(0.16), lineWidth: 2)
          Circle().trim(from: 0, to: w.percent / 100)
            .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .rotationEffect(.degrees(-90))
        }
        .frame(width: 11, height: 11)
        DotMatrixText(text: "\(Int(w.percent.rounded()))%", color: NotchTheme.bandInk, pitch: 1.75)
      }
      .help(help)
      .accessibilityElement()
      .accessibilityLabel("Claude plan, \(label): \(Int(w.percent.rounded())) percent")
    }
  }

  private var help: String {
    var parts: [String] = []
    if let w = usage.fiveHour {
      parts.append(loc("5-hour: \(Int(w.percent.rounded()))% · resets at \(ModuleCenter.clock(w.resetsAt))"))
    }
    if let w = usage.sevenDay {
      parts.append(loc("Weekly: \(Int(w.percent.rounded()))% · resets \(Self.day(w.resetsAt))"))
    }
    return loc("Claude plan") + "\n" + parts.joined(separator: "\n")
  }

  /// "Mon 07:53" (weekday in the app's language).
  static func day(_ d: Date) -> String {
    let f = DateFormatter()
    f.locale = AppLanguage.locale
    f.dateFormat = "EEE HH:mm"
    return f.string(from: d)
  }
}

/// agy (Antigravity CLI) plan usage in the panel band, beside Claude's ring: "agy", a ring and
/// the fullest agy window as % used. agy-bridge refreshes the reading only while an agy chat
/// runs, so a reading older than 15 minutes is greyed and shows its age. Every window in the
/// tooltip.
struct BandAgyUsage: View {
  let usage: AgyUsage
  let now: Date
  @Environment(\.notchTheme) private var theme

  var body: some View {
    if let f = usage.fullest {
      let stale = usage.isStale(at: now)
      let tint =
        stale ? Color.white.opacity(0.5)
        : f.percent >= 95 ? theme.error : f.percent >= 80 ? theme.needs : theme.working
      HStack(spacing: 4) {
        Text(verbatim: "agy")
          .font(.system(size: 9.5, weight: .bold))
          .foregroundStyle(Color(hex: 0x8AB4F8))
        ZStack {
          Circle().stroke(Color.white.opacity(0.16), lineWidth: 2)
          Circle().trim(from: 0, to: f.percent / 100)
            .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .rotationEffect(.degrees(-90))
        }
        .frame(width: 11, height: 11)
        DotMatrixText(text: "\(Int(f.percent.rounded()))%", color: NotchTheme.bandInk, pitch: 1.75)
        if stale {
          Text(RelativeTime.short(now.timeIntervalSince(usage.readAt)))
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(NotchTheme.bandSecondary)
            .lineLimit(1)
            .fixedSize()
        }
      }
      .opacity(stale ? 0.55 : 1)
      .help(help)
      .accessibilityElement()
      .accessibilityLabel(loc("agy plan, \(Int(f.percent.rounded())) percent used"))
    }
  }

  private var help: String {
    var lines = [loc("agy plan")]
    for p in usage.pools {
      switch (p.fiveHour, p.weekly) {
      case let (five?, week?):
        lines.append(loc("\(p.label): 5-hour \(Int(five.rounded()))% · week \(Int(week.rounded()))%"))
      case let (five?, nil):
        lines.append(loc("\(p.label): 5-hour \(Int(five.rounded()))%"))
      case let (nil, week?):
        lines.append(loc("\(p.label): week \(Int(week.rounded()))%"))
      case (nil, nil):
        continue
      }
    }
    lines.append(loc("Read \(RelativeTime.short(now.timeIntervalSince(usage.readAt)))"))
    return lines.joined(separator: "\n")
  }
}

/// Pomodoro set progress: one dot per focus block, filled when done.
struct RoundDots: View {
  let done: Int
  let total: Int
  let tint: Color

  var body: some View {
    HStack(spacing: 3) {
      ForEach(0..<total, id: \.self) { i in
        Circle().fill(i < done ? tint : Color.white.opacity(0.16)).frame(width: 5, height: 5)
      }
    }
    .accessibilityElement()
    .accessibilityLabel("\(done) of \(total) focus blocks done")
  }
}
