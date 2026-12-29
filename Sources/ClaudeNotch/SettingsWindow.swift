import AppKit
import ClaudeNotchCore
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

/// What the Settings window may do with the global shortcuts (the controller owns them).
@MainActor
struct ShortcutBridge {
  /// Registers a recorded shortcut; returns a localized error (previous one kept) or nil.
  var set: @MainActor (HotKeyRole, KeyCombo) -> String?
  var reset: @MainActor () -> Void
  /// Gives every role its default key with the preset's modifiers; returns, per role, why it
  /// kept its previous shortcut.
  var applyPreset: @MainActor (ShortcutPreset) -> [HotKeyRole: String]
  /// A recorder is listening: our hot keys step aside so the chord reaches it.
  var pause: @MainActor (Bool) -> Void
  var registered: @MainActor (HotKeyRole) -> Bool
}

/// Small Settings window (gear / right-click > Settings…).
@MainActor
final class SettingsWindowController {
  private var window: NSWindow?
  private let settings: NotchSettings
  private let shortcuts: ShortcutBridge
  private let modules: ModuleCenter
  private let accessibility: AccessibilityAccess

  init(
    settings: NotchSettings, shortcuts: ShortcutBridge, modules: ModuleCenter,
    accessibility: AccessibilityAccess
  ) {
    self.settings = settings
    self.shortcuts = shortcuts
    self.modules = modules
    self.accessibility = accessibility
  }

  func close() {
    window?.close()
  }

  /// Window number (debug screenshots).
  var windowNumber: Int? { window?.windowNumber }

  func show() {
    // The grant may have changed in System Settings since the window last showed.
    accessibility.refresh()
    if window == nil {
      let view = SettingsView(
        settings: settings, shortcuts: shortcuts, modules: modules, accessibility: accessibility)
      let hosting = NSHostingController(rootView: view)
      let w = NSWindow(contentViewController: hosting)
      w.title = loc("ClaudeNotch Settings")
      w.styleMask = [.titled, .closable]
      w.isReleasedWhenClosed = false
      w.setContentSize(NSSize(width: 480, height: 620))
      w.center()
      window = w
    }
    NSApp.activate()
    window?.makeKeyAndOrderFront(nil)
  }

  var isVisible: Bool { window?.isVisible ?? false }
}

struct SettingsView: View {
  @Bindable var settings: NotchSettings
  let shortcuts: ShortcutBridge
  let modules: ModuleCenter
  let accessibility: AccessibilityAccess
  /// Bumped after a change so the "could not be registered" notes re-read the registration state.
  @State private var revision = 0
  @State private var loginEnabled = SMAppService.mainApp.status == .enabled
  @State private var hooks = HookInstaller()
  @State private var city = ""
  @State private var loginError: String?
  /// The one recorder listening (starting another stops it).
  @State private var recordingRole: HotKeyRole?
  /// Roles the last preset could not change, with the reason (shown under each row).
  @State private var presetErrors: [HotKeyRole: String] = [:]
  /// Turning the shelf off would delete pinned items: the switch waits for this dialog.
  @State private var confirmShelfOff = false

  var body: some View {
    TabView {
      Form {
        Section("Appearance") {
          Picker(selection: $settings.displayMode) {
            ForEach(DisplayMode.allCases, id: \.self) { Text($0.title).tag($0) }
          } label: {
            HStack(spacing: 4) {
              Text("Screens")
              InfoButton(loc("Automatic: the notched screen, and a pill on the screen you work on if it is another one. Notched screen only: just that screen; with the lid closed, the main screen, and only when something needs you or you open the panel. All screens: also a pill on every other screen."))
            }
          }
          Picker(selection: $settings.density) {
            ForEach(Density.allCases, id: \.self) { Text($0.title).tag($0) }
          } label: {
            HStack(spacing: 4) {
              Text("Session rows")
              InfoButton(loc("Compact: one line per session; a session that needs you opens to full size. Detailed: every session at full size."))
            }
          }
          Picker(selection: $settings.statusColors) {
            ForEach(StatusColorScheme.allCases, id: \.self) { Text($0.title).tag($0) }
          } label: {
            HStack(spacing: 4) {
              Text("Status colors")
              InfoButton(loc("Classic: amber = needs you, red = error, blue = finished, grey = working. Colorblind-friendly: colors that stay apart for red-green color blindness, plus a sign for each state."))
            }
          }
          Toggle(isOn: $settings.openOnHover) {
            HStack(spacing: 4) {
              Text("Open the panel on hover")
              InfoButton(loc("Off: the notch still grows a little under the pointer, but only a click opens the panel."))
            }
          }
          Toggle(isOn: $settings.wingsMarkOnly) {
            HStack(spacing: 4) {
              Text("Show only a small mark beside the notch")
              InfoButton(loc("Off: for 4 s the notch grows sideways (its “wings”) with a short text, then becomes a small mark. On: only the mark. Only what blocks Claude, such as a permission request or a question, keeps its mark until you handle it."))
            }
          }
        }
        Section("Language") {
          Picker(selection: $settings.language) {
            ForEach(LanguageChoice.allCases, id: \.self) { Text($0.title).tag($0) }
          } label: {
            HStack(spacing: 4) {
              Text("App language")
              InfoButton(loc("System: Turkish when the Mac's first language is Turkish, English otherwise."))
            }
          }
          if settings.languageNeedsRestart {
            HStack {
              Text("The new language applies after a restart.")
                .font(.caption).foregroundStyle(.secondary)
              Spacer()
              if AppRelaunch.available {
                Button("Restart to apply") { AppRelaunch.now() }
              }
            }
          }
        }
        Section("Claude Code connection") {
          HStack {
            HStack(spacing: 4) {
              switch hooks.state {
              case .installed:
                Label("Claude Code connected", systemImage: "checkmark.circle.fill")
                  .foregroundStyle(.green)
              case .notInstalled:
                Label("Claude Code not connected", systemImage: "exclamationmark.triangle.fill")
                  .foregroundStyle(.orange)
              case .other:
                Label("Connected from another location", systemImage: "info.circle")
                  .foregroundStyle(.secondary)
              }
              InfoButton(hookInfo)
            }
            Spacer()
            if hooks.busy {
              ProgressView().controlSize(.small)
            } else if hooks.state == .installed {
              Button("Disconnect") { hooks.uninstall() }
            } else {
              Button(hooks.state == .notInstalled ? "Connect" : "Connect to this app") {
                hooks.install()
              }
            }
          }
          HStack {
            if hooks.statusLineConnected {
              Label("Plan usage connected", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            } else {
              Label("Plan usage not connected", systemImage: "info.circle")
                .foregroundStyle(.secondary)
            }
            Spacer()
            if !hooks.busy, hooks.state == .installed, !hooks.statusLineConnected {
              Button("Connect") { hooks.connectStatusLine() }
            }
          }
          // What Connect / Disconnect said (a failure too); the standing help is in the (i).
          if let message = hooks.message {
            Text(message)
              .font(.caption).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
              .textSelection(.enabled)
          }
        }
        Section("Startup") {
          Toggle("Open at login", isOn: Binding(
            get: { loginEnabled }, set: { setLogin($0) }))
          if let loginError {
            Text(loginError).font(.caption).foregroundStyle(.orange)
          }
          // Quitting in plain sight (also the power button in the panel's band, and ⌘Q here).
          HStack(spacing: 4) {
            Button("Quit ClaudeNotch") { NSApp.terminate(nil) }
            InfoButton(loc("After you quit, open ClaudeNotch from Spotlight to start it again."))
          }
        }
      }
      .formStyle(.grouped)
      .tabItem { Label("General", systemImage: "gearshape") }
      Form {
        Section("Calendar") {
          // The source comes first: choosing Google never triggers the macOS Calendar prompt.
          Picker(selection: $settings.calendarGoogle) {
            Text("macOS Calendar").tag(false)
            Text("Google Calendar").tag(true)
          } label: {
            HStack(spacing: 4) {
              Text("Source")
              InfoButton(loc("macOS Calendar: the calendars in the macOS Calendar app, also Google accounts added in Internet Accounts. macOS asks for calendar access once, when you turn on meetings."))
            }
          }
          .pickerStyle(.segmented)
          if settings.calendarGoogle {
            GoogleCalendarSettings(google: modules.google)
          }
          Toggle("Show meetings and remind me", isOn: $settings.calendarEnabled)
          if settings.calendarEnabled {
            Toggle(isOn: $settings.calendarOwnAlerts) {
              HStack(spacing: 4) {
                Text("Use the calendar’s own alert times")
                InfoButton(loc("On: you get a note at each alert time set for the meeting (e.g. 1 h and 10 min before); a meeting with no alerts gets no note. Off: 10 min before every meeting."))
              }
            }
            switch modules.calendarAccess {
            case .asking:
              Text("macOS is asking for calendar access…").font(.caption).foregroundStyle(.secondary)
            case .denied:
              HStack {
                Text("Calendar access was not granted.").font(.caption).foregroundStyle(.orange)
                Spacer()
                Button("Open System Settings") { modules.openCalendar() }
              }
            default:
              EmptyView()
            }
          }
        }
        Section("Timer and Pomodoro") {
          Toggle(isOn: $settings.timerEnabled) {
            HStack(spacing: 4) {
              Text("Timer")
              InfoButton(loc("Start it with ⏲ in the panel band. When this is off, the timer shortcut does nothing either."))
            }
          }
          if settings.timerEnabled {
            Picker(selection: $settings.timerStyle) {
              ForEach(TimerStyle.allCases, id: \.self) { Text($0.title).tag($0) }
            } label: {
              HStack(spacing: 4) {
                Text("Where the timer shows")
                InfoButton(loc("Beside: small, on the right of the notch, inside the menu bar; the browser tabs under it stay free. Under: the notch grows down with the time inside, larger, and covers what is just under the menu bar, such as browser tabs."))
              }
            }
            Picker(selection: Binding(
              get: { PomoPreset.match(settings) }, set: { $0.apply(to: settings) })
            ) {
              ForEach(PomoPreset.allCases, id: \.self) { Text($0.title).tag($0) }
            } label: {
              HStack(spacing: 4) {
                Text("Default Pomodoro")
                InfoButton(pomoInfo)
              }
            }
            Stepper(
              "Focus: \(settings.pomoFocus) min", value: $settings.pomoFocus, in: 5...180, step: 5)
            Stepper("Short break: \(settings.pomoShort) min", value: $settings.pomoShort, in: 1...60)
            Stepper(
              "Long break: \(settings.pomoLong) min", value: $settings.pomoLong, in: 1...90, step: 5)
            Stepper(
              "Focus rounds before a long break: \(settings.pomoRounds)", value: $settings.pomoRounds,
              in: 1...8)
          }
        }
        Section {
          Toggle(isOn: $settings.batteryEnabled) {
            HStack(spacing: 4) {
              Text("Charging and low battery notes")
              InfoButton(loc("A note beside the notch when you plug in the charger, and when the battery drops to 10%."))
            }
          }
          Toggle(isOn: $settings.spotifyEnabled) {
            HStack(spacing: 4) {
              Text("Spotify album art beside the notch")
              InfoButton(loc("Shows while Spotify is playing."))
            }
          }
          if settings.spotifyEnabled {
            Toggle(isOn: $settings.tuckEars) {
              HStack(spacing: 4) {
                Text("Hide the art behind the notch in apps")
                InfoButton(loc("Only its edge shows. On the desktop, in full screen and for 3 s after a track change, the art shows in full."))
              }
            }
          }
          if settings.spotifyEnabled && modules.spotify.denied {
            Text("Permission to control Spotify was not granted: System Settings > Privacy & Security > Automation > ClaudeNotch > Spotify.")
              .font(.caption).foregroundStyle(.orange)
              .fixedSize(horizontal: false, vertical: true)
          }
          Toggle(isOn: $settings.vpnEnabled) {
            HStack(spacing: 4) {
              Text("VPN state beside the notch")
              InfoButton(loc("A small lock beside the notch while a VPN is connected, and a short look when it connects, drops or fails. Works with any VPN app; nothing is sent over the network. Click the lock in the panel to see which VPN."))
            }
          }
          Toggle(isOn: $settings.weatherEnabled) {
            HStack(spacing: 4) {
              Text("Show the weather")
              InfoButton(loc("In the panel band, and a note beside the notch when rain is likely within 2 hours. Data from Open-Meteo, every 30 min. No location permission needed."))
            }
          }
          if settings.weatherEnabled {
            HStack {
              TextField(
                "City", text: $city, prompt: Text(modules.weather.place?.name ?? loc("e.g. Istanbul")))
                .onSubmit { modules.weather.search(city) }
              Button("Find") { modules.weather.search(city) }
                .disabled(city.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if !weatherHelp.isEmpty {
              Text(weatherHelp).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
          Toggle(isOn: $settings.usageEnabled) {
            HStack(spacing: 4) {
              Text("Claude plan usage")
              InfoButton(loc("Shows how much of your plan limit is used, as a percentage in the panel band."))
            }
          }
          if settings.usageEnabled {
            Toggle(isOn: $settings.weeklyUsageAlerts) {
              HStack(spacing: 4) {
                Text("Weekly limit warnings (80%, 95%)")
                InfoButton(loc("Newer Claude Code sends only the weekly limit, so with this off you get no usage warnings. When the 5-hour limit is sent too, only that one warns."))
              }
            }
          }
          if settings.usageEnabled && !modules.usage.hasData {
            HStack(alignment: .firstTextBaseline) {
              Text(hooks.statusLineConnected
                ? loc("Connected. Send a message in any Claude Code session to see the percentages.")
                : loc("Press Connect so the notch can read plan usage. Your status line keeps working as it is."))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
              Spacer()
              if !hooks.statusLineConnected && !hooks.busy {
                Button("Connect") { hooks.connectStatusLine() }
              }
            }
            // What Connect said (a failure too), here as on the General tab.
            if let message = hooks.message {
              Text(message).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            }
          }
          Toggle(isOn: shelfSwitch) {
            HStack(spacing: 4) {
              Text("Clipboard shelf")
              InfoButton(loc("Keeps your last 6 copied items (text, images, files). The clipboard is checked once a second; hidden copies from password managers are skipped."))
            }
          }
          .confirmationDialog(loc("Delete pinned items?"), isPresented: $confirmShelfOff) {
            Button(loc("Turn off and delete"), role: .destructive) { settings.shelfEnabled = false }
            Button(loc("Cancel"), role: .cancel) {}
          } message: {
            Text(loc("Turning the shelf off also deletes pinned items."))
          }
          if settings.shelfEnabled {
            Picker("Remove unpinned items after", selection: $settings.shelfExpiry) {
              ForEach(ShelfExpiry.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Toggle(
              "Delete pinned items when the shelf is turned off",
              isOn: $settings.shelfDeletePinsWhenOff)
            // What turning the shelf off deletes stays in sight (a data-loss fact).
            Text(shelfHelp).font(.caption).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        } header: {
          HStack(spacing: 4) {
            Text("Other modules")
            InfoButton(loc("Module notes never get ahead of Claude: while a Claude notification shows beside the notch, they wait their turn."))
          }
        }
      }
      .formStyle(.grouped)
      .tabItem { Label("Modules", systemImage: "square.grid.2x2") }
      Form {
        Section("Notification") {
          Picker(selection: $settings.peekDuration) {
            ForEach(PeekDuration.allCases, id: \.self) { Text($0.title).tag($0) }
          } label: {
            HStack(spacing: 4) {
              Text("Shortcut-opened panel stays open")
              InfoButton(peekHelp)
            }
          }
          Toggle(isOn: $settings.answerQuestionsInNotch) {
            HStack(spacing: 4) {
              Text("Answer Claude's questions in the notch")
              InfoButton(loc("On: Claude waits. Click the notch, pick an option (or press ⌃⌥1…4) and send, or hand it back to the terminal. Off: the terminal asks; the notch tells you and takes you to that tab. No wing shows while that terminal is in front."))
            }
          }
          Toggle(isOn: $settings.hideIslandsWhileTerminalInFront) {
            HStack(spacing: 4) {
              Text("Hide wings when the terminal is in front")
              InfoButton(loc("When the session's terminal app (not an editor) is in front, its permission requests, plans and waits show no wing beside the notch. They still wait in the panel; if unanswered, the mark comes back when you leave."))
            }
          }
          Toggle(isOn: $settings.focusActive) {
            HStack(spacing: 4) {
              Text("Act as if Focus is on")
              InfoButton(loc("A Focus such as Do Not Disturb is detected automatically and turns on Quiet or Meeting (Do Not Disturb means). This switch is a backup for when a Focus is not detected."))
            }
          }
          Picker(selection: $settings.dndMeans) {
            Text(AlertModeText.title(.quiet)).tag(AlertMode.quiet)
            Text(AlertModeText.title(.meeting)).tag(AlertMode.meeting)
          } label: {
            HStack(spacing: 4) {
              Text("Do Not Disturb means")
              InfoButton(loc("What ClaudeNotch does while a macOS Focus is on: Do Not Disturb or any other Focus."))
            }
          }
          Toggle(isOn: $settings.detectCalls) {
            HStack(spacing: 4) {
              Text("Detect calls")
              InfoButton(AlertModeText.detectInfo)
            }
          }
          if settings.systemFocus == .unknown && !NotchSettings.isDemo {
            Label(
              "Can't read the macOS Focus state; use the Shortcuts automations in the README.",
              systemImage: "exclamationmark.triangle.fill"
            )
            .font(.caption).foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
          }
          Toggle(isOn: $settings.terminalBell) {
            HStack(spacing: 4) {
              Text("Terminal bell for Claude notifications")
              InfoButton(loc("Claude Code's notifications (permission request, question, wait for input) ring that session's terminal bell; Ghostty shows 🔔 on the tab until you look. In Quiet and Meeting only those that need an answer ring."))
            }
          }
        }
        Section {
          HStack {
            if accessibility.trusted {
              Label("Accessibility: granted", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            } else {
              Label("Accessibility: not granted (optional)", systemImage: "circle.dashed")
                .foregroundStyle(.secondary)
              Spacer()
              Button("Allow Accessibility…") { accessibility.request() }
            }
          }
        } header: {
          HStack(spacing: 4) {
            Text("Faster Ghostty updates (Accessibility)")
            InfoButton(loc("Optional. With it, the notch sees Ghostty tab and split switches at once, instead of checking every 0.5 s. It is used for nothing else. Grant it in System Settings > Privacy & Security > Accessibility."))
          }
        }
        Section("Notification sounds") {
          ForEach(SoundEvent.allCases, id: \.self) { e in
            HStack {
              Toggle(e.title, isOn: Binding(
                get: { settings.soundEnabled(e) }, set: { settings.setSound(e, $0) }))
              Spacer()
              Picker(e.title, selection: Binding(
                get: { settings.soundName(e) },
                set: {
                  settings.setSoundName(e, $0)
                  NSSound(named: NSSound.Name($0))?.play()
                })
              ) {
                ForEach(NotchSettings.systemSounds, id: \.self) { Text($0).tag($0) }
              }
              .labelsHidden()
              .accessibilityLabel(e.title)
              .frame(width: 120)
              .disabled(!settings.soundEnabled(e))
            }
          }
          Picker(
            selection: Binding(get: { settings.mode }, set: { settings.pickMode($0) })
          ) {
            // Only the modes that can apply now: a pop-up's items ignore `.disabled`. The
            // line under it says why the others are missing.
            ForEach(AlertMode.allCases.filter { $0 >= settings.alertState.floor }, id: \.self) {
              Text(AlertModeText.title($0)).tag($0)
            }
          } label: {
            HStack(spacing: 4) {
              Text("Mode")
              InfoButton(AlertModeText.info)
            }
          }
          Text(AlertModeText.line(settings))
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
          Toggle(isOn: $settings.quietHours) {
            HStack(spacing: 4) {
              Text("Quiet hours")
              InfoButton(loc("ClaudeNotch plays no sound in these hours, timer and calendar chimes included. Everything still shows. The terminal bell is not muted. If From and To are the same, nothing is quiet."))
            }
          }
          if settings.quietHours {
            HStack {
              Picker("From", selection: $settings.quietStart) {
                ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) }
              }
              Picker("To", selection: $settings.quietEnd) {
                ForEach(0..<24, id: \.self) { Text(String(format: "%02d:00", $0)).tag($0) }
              }
            }
          }
        }
      }
      .formStyle(.grouped)
      .tabItem { Label("Notifications", systemImage: "bell") }
      Form {
        // No header: the tab's name already says it.
        Section {
          ForEach(HotKeyRole.configurable, id: \.self) { role in
            ShortcutRecorder(
              role: role, active: $recordingRole, combo: settings.shortcut(role),
              registered: revision >= 0 && shortcuts.registered(role),
              presetError: presetErrors[role],
              record: { combo in
                defer { revision += 1 }
                presetErrors[role] = nil
                return shortcuts.set(role, combo)
              },
              pause: shortcuts.pause)
          }
          // Safety facts (no focus taken, hold for a risky command, "Always" has no shortcut)
          // stay visible; the question keys are in the (i).
          HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(shortcutHelp).font(.caption).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
            InfoButton(shortcutInfo)
          }
          HStack {
            HStack(spacing: 4) {
              Button("Use Caps Lock (Hyper key)") {
                recordingRole = nil
                presetErrors = shortcuts.applyPreset(.hyper)
                revision += 1
              }
              .disabled(usesPreset(.hyper))
              InfoButton(loc("Sets every shortcut to ⌃⌥⇧⌘ + its usual key. Needs a tool that turns Caps Lock into ⌃⌥⇧⌘: Raycast (Settings > Advanced > Hyper Key), Hyperkey or Karabiner-Elements."))
            }
            Spacer(minLength: 8)
            Button("Reset to defaults") {
              recordingRole = nil
              shortcuts.reset()
              presetErrors = [:]
              revision += 1
            }
            .disabled(usesPreset(.standard))
          }
          HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text("While the panel is open: ⌘⏎ Allow · ⌘⇧⏎ Always · ⌘⌫ Deny · ←/→ requests · ↑/↓ sessions · ⏎ go to terminal · Esc close")
              .font(.caption).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
            InfoButton(loc("Space shows the full request. ⌘⇧⏎ first shows the rule it would add; press it again to add it."))
          }
        }
      }
      .formStyle(.grouped)
      .tabItem { Label("Shortcuts", systemImage: "keyboard") }
    }
    .frame(width: 480, height: 620)
  }

  /// The connection's (i): what Connect does, or where the hooks run from now.
  private var hookInfo: String {
    switch hooks.state {
    case .installed, .notInstalled:
      return loc("Connect adds hooks to ~/.claude/settings.json (after a backup), so status and permission requests reach the notch. It also links the status line for plan usage; yours keeps working. Other settings stay.")
    case .other(let path):
      return loc("The hooks run: \(path) (an install from source). If it works, you can leave it. Connect to this app switches them to this app’s copy.")
    }
  }

  /// Under the city field: a search note, or a nudge while no city is chosen; empty (hidden)
  /// once a city is set, since the data source is in the Weather (i).
  private var weatherHelp: String {
    switch modules.weather.searchNote {
    case .some(""): return loc("Searching…")
    case .some(let s): return s
    case .none:
      return modules.weather.place == nil ? loc("Type your city and press Find.") : ""
    }
  }

  /// What turning the shelf off (or quitting) deletes, with the current pin setting.
  private var shelfHelp: String {
    settings.shelfDeletePinsWhenOff
      ? loc("Turning the shelf off deletes every item, pinned ones too. Quitting the app deletes unpinned items.")
      : loc("Turning the shelf off, or quitting the app, deletes unpinned items. Pinned items stay.")
  }

  /// The Shelf switch: turning it off asks first when that would delete pinned items
  /// (`ModuleCenter.shelfOffDeletesPins`); otherwise it acts at once.
  private var shelfSwitch: Binding<Bool> {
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

  /// The Default Pomodoro (i) names the timer shortcut that opens the Pomodoro list.
  private var pomoInfo: String {
    let timer = settings.shortcut(.timer).display
    return loc("With no timer running, \(timer) opens the Pomodoro list. Return starts this layout; 1, 2 or 3 start Classic, Deep or Ultradian for that run only. This setting stays.")
  }

  /// Every shortcut is the preset's (default key + the preset's modifiers).
  private func usesPreset(_ preset: ShortcutPreset) -> Bool {
    HotKeyRole.configurable.allSatisfy {
      settings.shortcut($0) == KeyCombo.presetCombo($0, preset)
    }
  }

  private var shortcutHelp: String {
    let allow = settings.shortcut(.allow).display
    let deny = settings.shortcut(.deny).display
    return loc("\(allow) and \(deny) work in any app, only for the request on screen. For a risky command, hold \(allow). “Always” has no shortcut.")
  }

  private var shortcutInfo: String {
    let allow = settings.shortcut(.allow).display
    let deny = settings.shortcut(.deny).display
    return loc("They do not take focus from your app. On a question in the open panel: ⌃⌥1…4 pick an option, \(allow) goes on or sends the answer, \(deny) hands it to the terminal.")
  }

  private var peekHelp: String {
    let allow = settings.shortcut(.allow).display
    let deny = settings.shortcut(.deny).display
    return loc("A panel opened by \(allow) / \(deny) closes after this time. The request keeps waiting (about 10 min) and its mark stays. Hovering keeps the panel open. With only the mark showing, the first \(allow) / \(deny) brings the request back; the second one decides.")
  }

  private func setLogin(_ on: Bool) {
    let service = SMAppService.mainApp
    do {
      if on { try service.register() } else { try service.unregister() }
      // Remembered so a reinstalled copy (scripts/install-app.sh) registers itself again.
      UserDefaults.standard.set(on, forKey: "loginWanted")
      loginError = nil
    } catch {
      loginError = loc("Could not change it: \(error.localizedDescription). The app may need to be in /Applications.")
    }
    loginEnabled = service.status == .enabled
  }
}

/// One global shortcut: click, then press the new chord (Esc cancels).
struct ShortcutRecorder: View {
  let role: HotKeyRole
  /// Which recorder listens; another one starting stops this one.
  @Binding var active: HotKeyRole?
  let combo: KeyCombo
  let registered: Bool
  /// Why the last preset left this role unchanged (nil: it applied, or no preset was used).
  var presetError: String?
  let record: (KeyCombo) -> String?
  let pause: (Bool) -> Void
  @State private var recording = false
  @State private var monitor: Any?
  @State private var error: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      LabeledContent(role.title) {
        Button(action: toggle) {
          Text(recording ? loc("Press a shortcut…") : combo.display)
            .font(.system(.body, design: .rounded).weight(.semibold))
            .foregroundStyle(recording ? Color.accentColor : Color.primary)
            .frame(minWidth: 110)
        }
        // Explicit loc() so the tooltip is localized whichever .help overload is picked.
        .help(recording ? loc("Press the new shortcut; Esc cancels") : loc("Click to change"))
        .accessibilityLabel(role.title)
        .accessibilityValue(recording ? loc("Press a shortcut…") : combo.display)
      }
      if let error = error ?? presetError {
        Text(error).font(.caption).foregroundStyle(.orange)
      } else if !registered && !recording {
        Text("Could not set this shortcut; choose another one.")
          .font(.caption).foregroundStyle(.orange)
      }
    }
    .onDisappear(perform: stop)
    .onChange(of: active) { _, now in
      if now != role { stop() }
    }
  }

  private func toggle() {
    recording ? stop() : start()
  }

  private func start() {
    error = nil
    recording = true
    active = role
    pause(true)
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
      MainActor.assumeIsolated {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == UInt16(kVK_Escape) && flags.isEmpty {
          stop()
          return
        }
        guard let combo = KeyCombo(event: event) else {
          error = loc("Use at least one modifier key: ⌃, ⌥ or ⌘.")
          return
        }
        error = record(combo)
        stop()
      }
      return nil
    }
  }

  private func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    guard recording else { return }
    recording = false
    if active == role { active = nil }
    pause(false)
  }
}

/// Ready-made Pomodoro layouts; editing a value by hand shows "Custom".
enum PomoPreset: String, CaseIterable, Hashable {
  case classic
  case deep
  case ultradian
  case custom

  var title: String {
    switch self {
    case .classic: return loc("Classic · 25 / 5, long 15")
    case .deep: return loc("Deep · 50 / 10, long 30")
    case .ultradian: return loc("Ultradian · 90 / 20")
    case .custom: return loc("Custom")
    }
  }

  /// The same layouts as ⌃⌥P then 1, 2, 3 (`PomodoroChooser.builtIns`).
  private var values: (Int, Int, Int, Int)? {
    let l: PomodoroLayout
    switch self {
    case .classic: l = .classic
    case .deep: l = .deep
    case .ultradian: l = .ultradian
    case .custom: return nil
    }
    return (l.focus, l.short, l.long, l.rounds)
  }

  @MainActor
  static func match(_ s: NotchSettings) -> PomoPreset {
    allCases.first { p in
      guard let v = p.values else { return false }
      return v == (s.pomoFocus, s.pomoShort, s.pomoLong, s.pomoRounds)
    } ?? .custom
  }

  @MainActor
  func apply(to s: NotchSettings) {
    guard let v = values else { return }
    (s.pomoFocus, s.pomoShort, s.pomoLong, s.pomoRounds) = v
  }
}

/// Google Calendar connection: the OAuth client file, sign-in, status.
struct GoogleCalendarSettings: View {
  let google: GoogleCalendarModule

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        switch google.status {
        case .noClient:
          HStack(spacing: 4) {
            Button("Choose client file…") { google.chooseClientFile() }
            InfoButton(loc("The client file is kept in a file only you can read."))
          }
        case .signedOut, .failed:
          Button("Connect with Google") { google.signIn() }
          Button("Change client file…") { google.chooseClientFile() }
        case .signingIn:
          ProgressView().controlSize(.small)
          Text("Finish the Google sign-in in your browser…").font(.caption)
          Button("Cancel") { google.disconnect() }
        case .connected:
          Button("Sync now") { Task { await google.fetch() } }
          Button("Disconnect") { google.disconnect() }
        }
      }
      if !statusLine.isEmpty {
        Text(statusLine).font(.caption).foregroundStyle(statusColor)
          .fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
      }
    }
  }

  /// Empty (hidden) while signing in: the line beside Cancel already says it.
  private var statusLine: String {
    switch google.status {
    case .noClient:
      return loc("Create a “Desktop app” OAuth client in Google Cloud, then choose its JSON file (steps in the README).")
    case .signedOut: return loc("The client is ready. Next, press Connect with Google.")
    case .signingIn: return ""
    case .connected:
      let who = google.account.map { loc("\($0) connected") } ?? loc("Connected")
      let when = google.lastSync.map { loc(" · last sync \(ModuleCenter.clock($0))") } ?? ""
      return who + when + loc(" · read-only")
    case .failed(let m): return m
    }
  }

  private var statusColor: Color {
    if case .failed = google.status { return .orange }
    return .secondary
  }
}
