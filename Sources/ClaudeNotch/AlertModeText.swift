import ClaudeNotchCore
import Foundation

/// The words and symbols of the modes (`AlertMode`), shared by Quick settings, the band's 🔔
/// menu and the Settings window, so all three say the same thing.
enum AlertModeText {
  static func title(_ mode: AlertMode) -> String {
    switch mode {
    case .normal: return loc("Normal")
    case .quiet: return loc("Quiet")
    case .meeting: return loc("Meeting")
    }
  }

  /// The band button's symbol: a bell, a crossed-out bell, people for a meeting.
  static func icon(_ mode: AlertMode) -> String {
    switch mode {
    case .normal: return "bell"
    case .quiet: return "bell.slash"
    case .meeting: return "person.2.fill"
    }
  }

  static var info: String {
    loc("Normal: everything shows beside the notch and plays your ticked sounds. Quiet: what Claude waits on (questions, permission requests, plan approvals) shows as a small mark without a sound; Done and Error wait in the panel. Meeting: nothing shows beside the notch and nothing plays; everything waits in the panel. Timer and calendar chimes play only in Normal; a finished timer still turns violet.")
  }

  static var detectInfo: String {
    loc("Microphone in use (any app but dictation, usually also while you are muted in the call): Quiet. Camera in use: Meeting. Dictation is not a call: Superwhisper and the voice input of Claude Code and agy never count. Back to your own choice 30 s after both are off. Nothing is recorded: ClaudeNotch only asks macOS whether they are in use, the same thing the orange and green dots in the menu bar show.")
  }

  /// The band button's name.
  static func bandLabel(_ mode: AlertMode) -> String {
    let name = title(mode)
    return loc("Mode: \(name)")
  }

  /// The grey line under the Mode picker: why the mode is what it is (`ModeLine`).
  @MainActor static func line(_ settings: NotchSettings) -> String {
    let state = settings.alertState
    let ending =
      (state.reason == .camera && settings.cameraEnding)
      || (state.reason == .microphone && settings.micEnding)
    switch ModeLine.now(
      state: state, quietNow: settings.isQuiet(), quietEnd: settings.quietEnd, ending: ending)
    {
    case .automatic(.meeting, .focus):
      return loc("Do Not Disturb is on: Meeting until it ends.")
    case .automatic(_, .focus):
      return loc("Do Not Disturb is on: Quiet until it ends.")
    case .automatic(_, .camera):
      return loc("The camera is in use: Meeting until it ends.")
    case .automatic(_, .microphone):
      return loc("The microphone is in use: Quiet until it ends.")
    case .ending(_, .camera):
      return loc("The camera is off now: Meeting ends within 30 s.")
    case .ending(_, _):
      return loc("The microphone is off now: Quiet ends within 30 s.")
    case .quietHours(let end):
      let until = String(format: "%02d:00", end)
      return loc("Quiet hours now: no sound until \(until).")
    case .describes(.normal):
      return loc("Everything shows beside the notch and plays your ticked sounds.")
    case .describes(.quiet):
      return loc("Questions show without a sound. Done and Error wait in the panel.")
    case .describes(.meeting):
      return loc("Nothing shows or plays. Everything waits in the panel.")
    }
  }
}
