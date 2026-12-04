import ClaudeNotchCore
import SwiftUI

extension PomodoroChooser.Name {
  var title: String {
    switch self {
    case .classic: return loc("Classic")
    case .deep: return loc("Deep")
    case .ultradian: return loc("Ultradian")
    case .yours: return loc("Your layout")
    }
  }
}

extension PomodoroLayout {
  /// "25 / 5 · long 15 after 4".
  var summary: String {
    loc("\(focus) / \(short) · long \(long) after \(rounds)")
  }
}

/// ⌃⌥P with no timer going: three rows under the notch (1 Classic, 2 Deep, 3 Ultradian), the
/// Settings layout drawn white (⏎ starts it). Keys are handled by `NotchController` while the
/// chooser holds the keyboard; a click on a row starts it too.
struct PomodoroChooserView: View {
  let settings: NotchSettings
  let actions: NotchActions
  @Environment(\.notchTheme) private var theme

  /// The card's height for `rows` rows (header, 32 pt rows 5 pt apart, padding), measured on
  /// screen: 142 pt for three. The shape opens at it, so it never opens clipped or tall first.
  static func height(rows: Int) -> CGFloat { 142 + CGFloat(max(0, rows - 3)) * 37 }

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(alignment: .firstTextBaseline) {
        Text(loc("START A POMODORO"))
          .font(.system(size: 9.5, weight: .semibold)).tracking(0.5)
          .foregroundStyle(theme.tertiary)
        Spacer(minLength: 8)
        Text(loc("esc to close"))
          .font(.system(size: 10)).foregroundStyle(theme.tertiary)
      }
      .padding(.horizontal, 2)
      .padding(.bottom, 2)
      ForEach(PomodoroChooser.rows(default: settings.pomoLayout)) { row in
        ChooserRow(row: row) { actions.pickPomodoro(row.layout) }
      }
    }
    .padding(.horizontal, 10)
    .padding(.top, 6)
    .padding(.bottom, 10)
  }
}

private struct ChooserRow: View {
  let row: PomodoroChooser.Row
  let pick: () -> Void
  @State private var hover = false
  @Environment(\.notchTheme) private var theme

  var body: some View {
    let on = row.isDefault
    Button(action: pick) {
      HStack(spacing: 8) {
        Text(row.key.map(String.init) ?? "⏎")
          .font(.system(size: 10, weight: .bold)).monospacedDigit()
          .foregroundStyle(on ? theme.primaryText : theme.tertiary)
          .frame(width: 17, height: 17)
          .background(Circle().fill(on ? Color.black.opacity(0.12) : Color.white.opacity(0.08)))
        Text(row.name.title)
          .font(.system(size: 11.5, weight: .semibold))
          .foregroundStyle(on ? theme.primaryText : theme.ink)
          .lineLimit(1)
          .minimumScaleFactor(0.8)
          .frame(width: 74, alignment: .leading)
        Text(row.layout.summary)
          .font(.system(size: 11)).monospacedDigit()
          .foregroundStyle(on ? theme.primaryText.opacity(0.78) : theme.secondary)
          .lineLimit(1)
        Spacer(minLength: 0)
        if on, row.key != nil {
          Text("⏎ " + loc("default"))
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(theme.primaryText.opacity(0.62))
        }
      }
      .padding(.horizontal, 8)
      .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(on ? theme.primaryFill : Color.white.opacity(hover ? 0.10 : 0.06)))
      .overlay(
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .strokeBorder(on ? Color.clear : theme.hairline, lineWidth: 0.5))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hover = $0 }
    .accessibilityLabel("\(row.name.title), \(row.layout.summary)")
    .accessibilityHint(
      row.key.map { loc("Key \($0)") } ?? loc("Return"))
  }
}
