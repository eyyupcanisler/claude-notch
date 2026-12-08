import AppKit
import SwiftUI

/// Settings → Notifications, while the app cannot read macOS's Focus state
/// (`SystemFocusState.unknown`): Do Not Disturb then does not change the mode, so every sound
/// and wing goes on as in Normal. The usual cause is privacy: macOS lets an app read
/// ~/Library/DoNotDisturb only with Full Disk Access (other apps get "Operation not
/// permitted"), and after the app's first try it often lists the app in that pane, switched
/// off. So the note names Full Disk Access and opens its pane; the Shortcuts automations in the
/// README are the way without that access. It says "the usual fix" because the state is also
/// unknown when the file is missing or has a shape the app does not know (`SystemFocus.state`),
/// and Full Disk Access does not help there; the Shortcuts automations do.
struct FocusAccessNote: View {
  /// System Settings → Privacy & Security → Full Disk Access.
  static let settingsURL =
    "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Label(
        "Can't read the macOS Focus state, so Do Not Disturb doesn't quiet ClaudeNotch. The usual fix: turn on Full Disk Access for ClaudeNotch, then quit and reopen it.",
        systemImage: "exclamationmark.triangle.fill"
      )
      .font(.caption).foregroundStyle(.orange)
      .fixedSize(horizontal: false, vertical: true)
      Button("Open Full Disk Access…") {
        if let url = URL(string: Self.settingsURL) { NSWorkspace.shared.open(url) }
      }
      Text("No Full Disk Access? Two Shortcuts automations can tell ClaudeNotch about Do Not Disturb instead (see the README).")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}
