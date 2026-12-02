import Foundation

/// What mutes ClaudeNotch's sounds right now although their switches are on: the grey line
/// under the Sound card in Quick settings, so "why is there no sound?" is answered where the
/// sound switches are. Quiet hours mute every sound (`NotchSettings.play`), so they win over a
/// Focus, which mutes all but what blocks Claude (`FocusIslands.playsSound`,
/// `FocusIslands.playsModuleSound`). Silent mode is left out: its own switch sits on the
/// same card.
public enum SoundMute: Equatable, Sendable {
  /// Inside the quiet hours: no sound until `untilHour` (0-23).
  case quietHours(untilHour: Int)
  /// A macOS Focus (or the backup value) is on: only permission requests and questions sound.
  case focus

  /// Nil when nothing mutes the sounds now.
  public static func now(quietNow: Bool, quietEnd: Int, focusOn: Bool) -> SoundMute? {
    if quietNow { return .quietHours(untilHour: quietEnd) }
    if focusOn { return .focus }
    return nil
  }
}
