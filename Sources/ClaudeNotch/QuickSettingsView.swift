import ClaudeNotchCore
import SwiftUI

/// Quick settings inside the notch: ⚙ in the panel band turns the open panel into this page.
/// One page, no scrolling, live: every
/// control writes `NotchSettings` at once. Left column: Appearance, Timer, Automatic; right
/// column: Modules, Sound. Setup (Claude Code connection, calendar source, city, shortcuts, language)
/// stays in the window behind "All settings…".
struct QuickSettingsView: View {
  @Bindable var settings: NotchSettings
  let modules: ModuleCenter
  let actions: NotchActions
  @Environment(\.notchTheme) private var theme
  /// For plan usage's "Not connected yet" / Connect line. Made on appear, not as the property's
  /// initial value: this view is rebuilt whenever the panel redraws, and `HookInstaller.init`
  /// copies the bridge scripts and reads ~/.claude/settings.json.
  @State private var hooks: HookInstaller?
  /// Turning the shelf off was asked while it would delete pinned items: the inline
  /// confirmation under the Shelf switch shows instead of acting (no system dialog here).
  @State private var confirmShelfOff = false

  static let padding: CGFloat = 10
  static let columnSpacing: CGFloat = 10
  static let sectionSpacing: CGFloat = 10
  /// The panel band's height: the page has `NotchMetrics.maxHeight` minus this under it.
  var bandHeight: CGFloat = 0

  /// One page at its own height. Only when several warnings show at once and it would not
  /// fit under the band does it scroll, instead of being cut off at All settings….
  var body: some View {
    page.scrollsPast(NotchMetrics.maxHeight - bandHeight)
  }

  private var page: some View {
    VStack(alignment: .leading, spacing: 8) {
      header.notchEnter(0)
      EqualWidthHStack(spacing: Self.columnSpacing) {
        VStack(alignment: .leading, spacing: Self.sectionSpacing) {
          appearance
          timer
          automatic
        }
        VStack(alignment: .leading, spacing: Self.sectionSpacing) {
          moduleSection
          sound
        }
      }
      .notchEnter(1)
      footer.notchEnter(2)
    }
    .padding(.horizontal, Self.padding)
    .padding(.top, 4)
    .padding(.bottom, 12)
    .onAppear { if hooks == nil { hooks = HookInstaller() } }
    .onChange(of: settings.shelfEnabled) { _, _ in confirmShelfOff = false }
  }

  // MARK: Header and footer

  private var header: some View {
    HStack(spacing: 6) {
      PanelTextButton(title: "‹ " + loc("Back"), accessibility: loc("Back")) {
        actions.toggleQuickSettings()
      }
      Text(loc("Quick settings"))
        .font(.system(size: 12.5, weight: .semibold))
        .foregroundStyle(theme.ink)
        .lineLimit(1)
        .accessibilityAddTraits(.isHeader)
      Spacer(minLength: 0)
    }
  }

  private var footer: some View {
    HStack(spacing: 8) {
      Text(loc("Claude Code connection, calendar, city, shortcuts, language…"))
        .font(.system(size: 10.5))
        .foregroundStyle(theme.tertiary)
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: 8)
      SmallButton(title: loc("All settings…"), style: .secondary) { actions.openSettings() }
        .fixedSize()
    }
    .padding(.horizontal, 2)
  }

  // MARK: Left column

  private var appearance: some View {
    QuickSection(title: loc("Appearance")) {
      QuickPicker(
        label: loc("Session rows"),
        info: loc("Compact: one line per session; a session that needs you opens to full size. Detailed: every session at full size."),
        options: Density.allCases.map { Segment(value: $0, title: $0.title) },
        selection: $settings.density)
      QuickPicker(
        label: loc("Status colors"),
        info: loc("Classic: amber = needs you, red = error, blue = finished, grey = working. Colorblind-friendly: colors that stay apart for red-green color blindness, plus a sign for each state."),
        options: StatusColorScheme.allCases.map { Segment(value: $0, title: $0.title) },
        selection: $settings.statusColors)
      QuickSwitch(
        title: loc("Open the panel on hover"),
        info: loc("Off: the notch still grows a little under the pointer, but only a click opens the panel."),
        isOn: $settings.openOnHover)
      QuickSwitch(
        title: loc("Show only a small mark"),
        info: loc("Off: for 4 s the notch grows sideways (its “wings”) with a short text, then becomes a small mark. On: only the mark. Only what blocks Claude, such as a permission request or a question, keeps its mark until you handle it."),
        isOn: $settings.wingsMarkOnly)
    }
  }

  private var timer: some View {
    QuickSection(title: loc("Timer")) {
      QuickSwitch(
        title: loc("Timer"),
        info: loc("Start it with ⏲ in the panel band. When this is off, the timer shortcut does nothing either."),
        isOn: $settings.timerEnabled)
      if settings.timerEnabled {
        QuickPicker(
          label: loc("Where the timer shows"),
          info: loc("Beside: small, on the right of the notch, inside the menu bar; the browser tabs under it stay free. Under: the notch grows down with the time inside, larger, and covers what is just under the menu bar, such as browser tabs."),
          options: TimerStyle.allCases.map { Segment(value: $0, title: $0.title) },
          selection: $settings.timerStyle)
        QuickPicker(
          label: loc("Default Pomodoro"), info: pomodoroInfo, options: pomodoroOptions,
          selection: Binding(
            get: { PomoPreset.match(settings) }, set: { $0.apply(to: settings) }))
      }
    }
  }

  /// The three ready-made layouts; "Custom" only while the minutes match none of them (it is
  /// then the selected one, and picking it changes nothing: `PomoPreset.apply`).
  private var pomodoroOptions: [Segment<PomoPreset>] {
    var options = [
      Segment(value: PomoPreset.classic, title: loc("25 / 5")),
      Segment(value: PomoPreset.deep, title: loc("50 / 10")),
      Segment(value: PomoPreset.ultradian, title: loc("90 / 20")),
    ]
    if PomoPreset.match(settings) == .custom {
      options.append(Segment(value: .custom, title: loc("Custom")))
    }
    return options
  }

  private var pomodoroInfo: String {
    let key = settings.shortcut(.timer).display
    return loc("With no timer running, \(key) opens the Pomodoro list. Return starts this layout; 1, 2 or 3 start Classic 25 / 5, Deep 50 / 10 or Ultradian 90 / 20 (focus / break minutes) for that run only. Set your own minutes in All settings.")
  }

  // MARK: Right column

  private var moduleSection: some View {
    QuickSection(title: loc("Modules")) {
      Group {
        QuickSwitch(
          title: loc("Calendar"),
          info: loc("Shows meetings in the panel and reminds you of them. With macOS Calendar, macOS asks for access the first time. Source and alert times: All settings."),
          isOn: $settings.calendarEnabled)
        if settings.calendarEnabled { calendarStatus }
      }
      Group {
        QuickSwitch(
          title: loc("Spotify"), info: loc("Album art beside the notch while Spotify plays."),
          isOn: $settings.spotifyEnabled)
        if settings.spotifyEnabled && modules.spotify.denied {
          QuickNote(
            text: loc("Permission to control Spotify was not granted: System Settings > Privacy & Security > Automation > ClaudeNotch > Spotify."),
            warning: true)
        }
      }
      QuickSwitch(
        title: loc("VPN"),
        info: loc("A small lock beside the notch while a VPN is connected, and a short look when it connects, drops or fails. Works with any VPN app; nothing is sent over the network. Click the lock in the panel to see which VPN."),
        isOn: $settings.vpnEnabled)
      Group {
        QuickSwitch(
          title: loc("Weather"),
          info: loc("Weather in the panel band, and a note beside the notch when rain is likely within 2 hours. Set the city in All settings."),
          isOn: $settings.weatherEnabled)
        if settings.weatherEnabled && modules.weather.place == nil {
          QuickNote(text: loc("Set your city in All settings."), warning: true)
        }
      }
      Group {
        QuickSwitch(
          title: loc("Claude plan usage"),
          info: loc("Shows how much of your plan limit is used, as a percentage in the panel band."),
          isOn: $settings.usageEnabled)
        if settings.usageEnabled && !modules.usage.hasData, let hooks { usageStatus(hooks) }
      }
      QuickSwitch(
        title: loc("Battery"),
        info: loc("A note beside the notch when you plug in the charger, and when the battery drops to 10%."),
        isOn: $settings.batteryEnabled)
      Group {
        QuickSwitch(
          title: loc("Shelf"),
          info: loc("Keeps your last 6 copied items (text, images, files). Turning it off deletes unpinned items."),
          isOn: shelfBinding)
        if confirmShelfOff && settings.shelfEnabled { shelfConfirmation }
      }
    }
  }

  /// The calendar's state under its switch, decided as the Settings window does: the macOS
  /// source by `modules.calendarAccess`, the Google source by `modules.google.status`.
  @ViewBuilder
  private var calendarStatus: some View {
    if settings.calendarGoogle {
      switch modules.google.status {
      case .noClient, .signedOut:
        HStack(spacing: 4) {
          QuickNote(text: loc("Google Calendar not connected"), warning: true)
            .fixedSize()
          InfoButton(
            loc("Set it up in All settings: first the client file, then the Google sign-in."),
            tint: theme.tertiary)
          Spacer(minLength: 0)
        }
      case .signingIn:
        QuickNote(text: loc("Finish the Google sign-in in your browser…"), warning: false)
      case .failed(let message):
        QuickNote(text: message, warning: true, selectable: true)
      case .connected:
        EmptyView()
      }
    } else {
      switch modules.calendarAccess {
      case .asking:
        QuickNote(text: loc("macOS is asking for calendar access…"), warning: false)
      case .denied:
        VStack(alignment: .leading, spacing: 4) {
          QuickNote(text: loc("Calendar access was not granted."), warning: true)
          SmallButton(title: loc("Open System Settings"), style: .secondary) {
            modules.openCalendar()
          }
          .fixedSize()
        }
      case .off, .granted:
        EmptyView()
      }
    }
  }

  /// Plan usage on but no numbers yet: connect the status line (as on the window's Modules
  /// tab), or wait for Claude Code's next message; what Connect said shows under it.
  @ViewBuilder
  private func usageStatus(_ hooks: HookInstaller) -> some View {
    if hooks.statusLineConnected {
      QuickNote(
        text: loc("Connected. Send a message in any Claude Code session to see the percentages."),
        warning: false)
    } else {
      HStack(spacing: 4) {
        QuickNote(text: loc("Not connected yet"), warning: true)
          .fixedSize()
        InfoButton(
          loc("Claude Code gives plan usage only to its status line. Connect lets the notch read it; your status line keeps working as it is."),
          tint: theme.tertiary)
        Spacer(minLength: 6)
        if hooks.busy {
          ProgressView().controlSize(.small)
        } else {
          SmallButton(title: loc("Connect"), style: .secondary) { hooks.connectStatusLine() }
            .fixedSize()
        }
      }
    }
    if let message = hooks.message {
      QuickNote(text: message, warning: false, selectable: true)
    }
  }

  /// Turning the shelf off asks first when it would also delete pinned items
  /// (`ModuleCenter.shelfOffDeletesPins`); otherwise the switch acts at once.
  private var shelfBinding: Binding<Bool> {
    Binding(
      get: { settings.shelfEnabled },
      set: { on in
        if !on && modules.shelfOffDeletesPins {
          confirmShelfOff = true
        } else {
          settings.shelfEnabled = on
        }
      })
  }

  private var shelfConfirmation: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(loc("Delete pinned items?"))
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(theme.ink)
      QuickNote(text: loc("Turning the shelf off also deletes pinned items."), warning: true)
      HStack(spacing: 6) {
        SmallButton(title: loc("Cancel"), style: .secondary) { confirmShelfOff = false }
          .fixedSize()
        SmallButton(title: loc("Turn off and delete"), style: .primary) {
          settings.shelfEnabled = false
          confirmShelfOff = false
        }
        .fixedSize()
      }
    }
  }

  /// Claude's sounds first (one switch for all four, a tick for each), then the mode and a
  /// grey line saying why it is what it is, then the quiet hours: everything about "why is
  /// there no sound?" on one card, without the Settings window.
  private var sound: some View {
    QuickSection(title: loc("Sound")) {
      QuickSwitch(
        title: loc("Claude sounds"),
        info: loc("A sound when Claude asks for permission, asks a question, finishes or hits an error. Tick only the ones you want; ticking one plays it once. Change each sound in All settings. Timer and calendar chimes are separate."),
        isOn: claudeSoundsBinding)
      SoundTicks(settings: settings)
      QuickPicker(
        label: loc("Mode"), info: AlertModeText.info,
        options: AlertMode.allCases.map {
          Segment(value: $0, title: AlertModeText.title($0), enabled: $0 >= settings.alertState.floor)
        },
        selection: modeBinding)
      QuickNote(text: AlertModeText.line(settings), warning: false)
      QuickSwitch(title: loc("Quiet hours"), info: quietInfo, isOn: $settings.quietHours)
    }
  }

  /// The picker shows the mode the app acts on; picking another writes the user's own choice
  /// (`pickMode`; a weaker one than an automatic level is greyed: it cannot apply now).
  private var modeBinding: Binding<AlertMode> {
    Binding(get: { settings.mode }, set: { settings.pickMode($0) })
  }

  /// What switches the mode by itself: a Focus (Quiet or Meeting) and calls.
  private var automatic: some View {
    QuickSection(title: loc("Automatic")) {
      QuickInlinePicker(
        label: loc("Do Not Disturb means"),
        info: loc("What ClaudeNotch does while a macOS Focus is on: Do Not Disturb or any other Focus."),
        options: [AlertMode.quiet, .meeting].map { Segment(value: $0, title: AlertModeText.title($0)) },
        selection: $settings.dndMeans)
      QuickSwitch(
        title: loc("Detect calls"), info: AlertModeText.detectInfo, isOn: $settings.detectCalls)
    }
  }

  /// Turning Claude's sounds on plays the first one as a sample, so you hear at once that it
  /// works (and how loud it is).
  private var claudeSoundsBinding: Binding<Bool> {
    Binding(
      get: { settings.claudeSounds },
      set: { on in
        settings.claudeSounds = on
        if on, let first = SoundEvent.allCases.first { settings.preview(first) }
      })
  }

  /// "22:00", formatted as the window's From / To pickers show the hours.
  private var quietInfo: String {
    let start = String(format: "%02d:00", settings.quietStart)
    let end = String(format: "%02d:00", settings.quietEnd)
    return loc("No ClaudeNotch sound plays from \(start) to \(end), timer and calendar chimes included; everything still shows. The terminal bell is not muted. Change the hours in All settings.")
  }
}

// MARK: - Building blocks (styled for the black panel)

/// A titled group: a small uppercase header over a raised, rounded card.
private struct QuickSection<Content: View>: View {
  let title: String
  @ViewBuilder let content: Content
  @Environment(\.notchTheme) private var theme

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
    VStack(alignment: .leading, spacing: 5) {
      // Cased in the app's UI language (Turkish i -> İ), not the root locale.
      Text(title.uppercased(with: AppLanguage.locale))
        .font(.system(size: 9.5, weight: .semibold))
        .tracking(0.6)
        .foregroundStyle(theme.tertiary)
        .padding(.horizontal, 4)
        .accessibilityAddTraits(.isHeader)
      VStack(alignment: .leading, spacing: 4) {
        content
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(shape.fill(theme.raised))
      .overlay(shape.strokeBorder(theme.hairline, lineWidth: 0.5))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// A grey status line, or an amber one for something to fix, under its switch. Wraps.
private struct QuickNote: View {
  let text: String
  let warning: Bool
  var selectable = false
  @Environment(\.notchTheme) private var theme

  var body: some View {
    let line = Text(text)
      .font(.system(size: 10.5))
      .foregroundStyle(warning ? theme.needs : theme.secondary)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
    if selectable {
      line.textSelection(.enabled)
    } else {
      line
    }
  }
}

/// One setting on a line: its name, the (i), and a switch on the right. A click on the name
/// flips it too; VoiceOver sees one switch named by the title.
private struct QuickSwitch: View {
  let title: String
  let info: String
  @Binding var isOn: Bool
  @Environment(\.notchTheme) private var theme

  var body: some View {
    HStack(spacing: 4) {
      Text(title)
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(theme.ink)
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .contentShape(Rectangle())
        .onTapGesture { isOn.toggle() }
        .accessibilityHidden(true)
      InfoButton(info, tint: theme.tertiary)
      Spacer(minLength: 8)
      PanelSwitch(isOn: $isOn, label: title)
    }
    .frame(minHeight: 24)
  }
}

/// Claude's four sounds as ticks under the "Claude sounds" switch: on one line when they fit
/// (English and Turkish do at the 600 pt panel), else two per line, else one per line.
/// Ticking one plays its sound once, so you hear what you will get. Not private: the tests
/// check that they fit on one line.
struct SoundTicks: View {
  @Bindable var settings: NotchSettings

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 10) {
        ForEach(SoundEvent.allCases, id: \.self) { tick($0) }
      }
      Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 0) {
        GridRow {
          tick(.permission)
          tick(.question)
        }
        GridRow {
          tick(.done)
          tick(.error)
        }
      }
      VStack(alignment: .leading, spacing: 0) {
        ForEach(SoundEvent.allCases, id: \.self) { tick($0) }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func tick(_ e: SoundEvent) -> some View {
    SoundTick(
      title: e.shortTitle, label: e.title,
      isOn: Binding(
        get: { settings.soundEnabled(e) },
        set: { on in
          settings.setSound(e, on)
          if on { settings.preview(e) }
        }))
  }
}

/// A tick box and its word, for the black panel: an off-white box with a dark tick when on
/// (the Allow button's colors), an outlined box when off. Press: the app's `PressScale`; the
/// box fills with `Motion.tick` (color and opacity only); hover changes are instant. VoiceOver
/// sees a standard switch named `label`.
private struct SoundTick: View {
  let title: String
  let label: String
  @Binding var isOn: Bool
  @State private var hover = false
  @Environment(\.notchTheme) private var theme

  var body: some View {
    let box = RoundedRectangle(cornerRadius: 3.5, style: .continuous)
    Button { isOn.toggle() } label: {
      HStack(spacing: 5) {
        ZStack {
          box.fill(isOn ? theme.primaryFill : Color.white.opacity(hover ? 0.1 : 0.04))
          box.strokeBorder(Color.white.opacity(isOn ? 0 : (hover ? 0.55 : 0.4)), lineWidth: 1)
          Image(systemName: "checkmark")
            .font(.system(size: 7.5, weight: .heavy))
            .foregroundStyle(theme.primaryText)
            .opacity(isOn ? 1 : 0)
        }
        .frame(width: 12, height: 12)
        Text(title)
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(isOn || hover ? theme.ink : theme.secondary)
          .lineLimit(1)
          .fixedSize()
      }
      .frame(minHeight: 22)
      .contentShape(Rectangle())
    }
    .buttonStyle(PressScale())
    .onHover { hover = $0 }
    .animation(Motion.tick, value: isOn)
    .accessibilityRepresentation {
      Toggle(label, isOn: $isOn)
    }
  }
}

/// A label with its (i) above a segmented choice.
private struct QuickPicker<Value: Hashable>: View {
  let label: String
  let info: String
  let options: [Segment<Value>]
  @Binding var selection: Value
  @Environment(\.notchTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 4) {
        Text(label)
          .font(.system(size: 10.5, weight: .medium))
          .foregroundStyle(theme.secondary)
          .lineLimit(1)
          .accessibilityHidden(true)
        InfoButton(info, tint: theme.tertiary)
      }
      PanelSegmented(label: label, options: options, selection: $selection)
    }
    .padding(.vertical, 1)
  }
}

/// A setting on one line with a short segmented control on the right ("Do Not Disturb means
/// [Quiet | Meeting]"); the name wraps before the control shrinks.
private struct QuickInlinePicker<Value: Hashable>: View {
  let label: String
  let info: String
  let options: [Segment<Value>]
  @Binding var selection: Value
  @Environment(\.notchTheme) private var theme

  var body: some View {
    HStack(spacing: 4) {
      Text(label)
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(theme.ink)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityHidden(true)
      InfoButton(info, tint: theme.tertiary)
      Spacer(minLength: 6)
      PanelSegmented(label: label, options: options, selection: $selection)
        .frame(width: 136)
    }
    .frame(minHeight: 28)
  }
}

/// One option of a `PanelSegmented`.
private struct Segment<Value: Hashable>: Identifiable {
  let value: Value
  let title: String
  /// False: shown greyed and cannot be picked (a mode weaker than an automatic one).
  var enabled = true
  var id: Value { value }
}

/// A segmented control for the black panel: equal-width segments, the picked one drawn in the
/// Allow button's off-white. When an option does not fit in its equal share (a long Turkish
/// title), it becomes a compact pop-up menu instead. VoiceOver sees a standard picker.
private struct PanelSegmented<Value: Hashable>: View {
  let label: String
  let options: [Segment<Value>]
  @Binding var selection: Value
  @Environment(\.notchTheme) private var theme

  var body: some View {
    ViewThatFits(in: .horizontal) {
      segments
      menu
    }
    .accessibilityRepresentation {
      Picker(label, selection: $selection) {
        ForEach(options) { Text($0.title).tag($0.value).disabled(!$0.enabled) }
      }
      .pickerStyle(.segmented)
    }
  }

  private var track: RoundedRectangle { RoundedRectangle(cornerRadius: 8, style: .continuous) }

  private var segments: some View {
    EqualWidthHStack(spacing: 2) {
      ForEach(options) { option in
        SegmentButton(
          title: option.title, selected: option.value == selection, enabled: option.enabled
        ) {
          selection = option.value
        }
      }
    }
    .padding(2)
    .background(track.fill(Color.white.opacity(0.05)))
    .overlay(track.strokeBorder(theme.hairline, lineWidth: 0.5))
  }

  private var menu: some View {
    Menu {
      Picker(label, selection: $selection) {
        ForEach(options) { Text($0.title).tag($0.value).disabled(!$0.enabled) }
      }
      .pickerStyle(.inline)
      .labelsHidden()
    } label: {
      HStack(spacing: 4) {
        Text(options.first { $0.value == selection }?.title ?? "")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(theme.ink)
          .lineLimit(1)
          .truncationMode(.tail)
        Spacer(minLength: 4)
        Image(systemName: "chevron.up.chevron.down")
          .font(.system(size: 8.5, weight: .semibold))
          .foregroundStyle(theme.tertiary)
      }
      .padding(.horizontal, 9)
      .frame(maxWidth: .infinity, minHeight: 28)
      .background(track.fill(Color.white.opacity(0.05)))
      .overlay(track.strokeBorder(theme.hairline, lineWidth: 0.5))
      .contentShape(Rectangle())
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct SegmentButton: View {
  let title: String
  let selected: Bool
  var enabled = true
  let action: () -> Void
  @State private var hover = false
  @Environment(\.notchTheme) private var theme

  var body: some View {
    Button(action: action) {
      Text(title)
        .font(.system(size: 11, weight: selected ? .semibold : .medium))
        .monospacedDigit()
        .foregroundStyle(
          selected ? theme.primaryText
            : !enabled ? theme.tertiary.opacity(0.6) : (hover ? theme.ink : theme.secondary))
        .lineLimit(1)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 24)
        .background(
          RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(selected ? theme.primaryFill : (hover && enabled ? theme.faint : .clear)))
        .contentShape(Rectangle())
    }
    .buttonStyle(PressScale())
    .disabled(!enabled)
    .onHover { hover = $0 }
  }
}

/// An on/off switch for the black panel: off-white track when on (the Allow button's fill),
/// dim when off. VoiceOver sees a standard switch named `label`.
private struct PanelSwitch: View {
  @Binding var isOn: Bool
  let label: String
  @State private var hover = false
  @Environment(\.notchTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Button { isOn.toggle() } label: {
      ZStack(alignment: isOn ? .trailing : .leading) {
        Capsule()
          .fill(isOn ? theme.primaryFill : Color.white.opacity(hover ? 0.2 : 0.14))
        Circle()
          .fill(isOn ? theme.primaryText : theme.ink.opacity(0.85))
          .padding(2)
      }
      .frame(width: 28, height: 16)
      .frame(width: 32, height: 24)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hover = $0 }
    .animation(
      reduceMotion ? Motion.crossfade : .spring(response: 0.2, dampingFraction: 1), value: isOn)
    .accessibilityRepresentation {
      Toggle(label, isOn: $isOn)
    }
  }
}

/// A plain text button in the panel's grey ink (‹ Back), with a faint pill on hover.
private struct PanelTextButton: View {
  let title: String
  let accessibility: String
  let action: () -> Void
  @State private var hover = false
  @Environment(\.notchTheme) private var theme

  var body: some View {
    Button(action: action) {
      Text(title)
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(hover ? theme.ink : theme.secondary)
        .padding(.horizontal, 7)
        .frame(minHeight: 24)
        .background(
          RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hover ? theme.faint : .clear))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hover = $0 }
    .accessibilityLabel(accessibility)
  }
}

/// Lays its children side by side in equal widths, top-aligned. Its ideal width is the widest
/// child's ideal width times the count, so inside `ViewThatFits` it is chosen only when every
/// child fits in its equal share.
private struct EqualWidthHStack: Layout {
  var spacing: CGFloat = 0

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard !subviews.isEmpty else { return .zero }
    let gaps = spacing * CGFloat(subviews.count - 1)
    let width: CGFloat
    if let proposed = proposal.width, proposed.isFinite {
      width = proposed
    } else {
      let widest = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
      width = widest * CGFloat(subviews.count) + gaps
    }
    let column = max(0, (width - gaps) / CGFloat(subviews.count))
    let height = subviews.map {
      $0.sizeThatFits(ProposedViewSize(width: column, height: nil)).height
    }.max() ?? 0
    return CGSize(width: width, height: height)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    guard !subviews.isEmpty else { return }
    let gaps = spacing * CGFloat(subviews.count - 1)
    let column = max(0, (bounds.width - gaps) / CGFloat(subviews.count))
    for (i, subview) in subviews.enumerated() {
      let x = bounds.minX + CGFloat(i) * (column + spacing)
      subview.place(
        at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
        proposal: ProposedViewSize(width: column, height: nil))
    }
  }
}

extension View {
  /// This view at its own height while that is at most `limit`; taller, it is `limit` high and
  /// scrolls. Laid out at its ideal height, as the panel lays out its body: a scroll view takes
  /// its content's height there, and the frame stops it at `limit`. No bounce while it fits.
  func scrollsPast(_ limit: CGFloat) -> some View {
    ScrollView(.vertical) { self }
      .scrollBounceBehavior(.basedOnSize)
      .frame(maxHeight: max(0, limit))
      .fixedSize(horizontal: false, vertical: true)
  }
}
