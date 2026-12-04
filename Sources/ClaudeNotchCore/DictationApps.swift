import Foundation

/// Apps whose microphone use is dictation, not a call: Detect calls (`AlertModes`) ignores
/// them, so a dictated prompt does not put the notch in Quiet (the user's choice, 2026-12-02,
/// after one Superwhisper sentence gave about 33 s of Quiet).
///
/// macOS names the app behind each audio process by its bundle ID, also for a command-line
/// tool (Claude Code reports `com.anthropic.claude-code` although its program file is named
/// after its version), so the bundle ID decides first (a helper's ID starts with its app's);
/// the program's own file name is the fallback (agy reports no ID). The programs that started
/// it never count: a browser started from agy that joins a Meet call is still a call.
public enum DictationApps {
  /// Bundle IDs, and prefixes of them ending in "." (a helper's ID starts with its app's).
  /// Measured on the user's Mac: Superwhisper, Claude Code. The others are well-known
  /// dictation apps, not measured here.
  public static let bundleIDs: Set<String> = [
    "com.superduper.superwhisper",
    "com.anthropic.claude-code",
    "com.electron.wispr-flow",
    "com.goodsnooze.MacWhisper",
    "com.prakashjoshipax.VoiceInk",
  ]

  /// Program file names (any case). agy (the Antigravity CLI, measured) reports no bundle ID:
  /// its program `~/.local/bin/agy` tells.
  public static let programs: Set<String> = [
    "agy", "superwhisper", "macwhisper", "voiceink", "wispr flow",
  ]

  /// Whether the process using the microphone is dictation: its bundle ID (or the app it
  /// belongs to, by prefix) is listed, or its own program file (`program`, a path) is.
  public static func isDictation(bundleID: String?, program: String?) -> Bool {
    if let id = bundleID?.lowercased(), !id.isEmpty {
      for listed in bundleIDs.map({ $0.lowercased() })
      where id == listed || id.hasPrefix(listed + ".") {
        return true
      }
    }
    guard let program, !program.isEmpty else { return false }
    let name = (program as NSString).lastPathComponent.lowercased()
    return programs.contains { $0.lowercased() == name }
  }
}
