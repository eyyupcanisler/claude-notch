import ClaudeNotchCore
import SwiftUI

/// An (i) beside a setting: its longer explanation in a small popover, so the setting itself
/// stays one short line. Opens on hover (after a moment, so passing over it does nothing) and
/// on click; VoiceOver reads it as "More information" with the text as its hint. Used in the
/// Settings window and on the Quick settings page in the notch.
struct InfoButton: View {
  let text: String
  /// The icon's color; nil = the system's secondary color (the window). The notch passes its
  /// theme's color, since the black panel is not a system background.
  var tint: Color?
  @State private var shown = false
  /// Opened by a click: it stays open when the pointer leaves the icon (to read it in peace)
  /// until a second click or a click elsewhere closes it.
  @State private var pinned = false
  @State private var hoverTask: Task<Void, Never>?

  init(_ text: String, tint: Color? = nil) {
    self.text = text
    self.tint = tint
  }

  var body: some View {
    Button {
      hoverTask?.cancel()
      if shown && pinned {
        shown = false
      } else {
        shown = true
        pinned = true
      }
    } label: {
      Image(systemName: "info.circle")
        .font(.system(size: 11, weight: .regular))
        .foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { inside in
      hoverTask?.cancel()
      if inside {
        hoverTask = Task { @MainActor in
          try? await Task.sleep(for: .milliseconds(300))
          guard !Task.isCancelled else { return }
          shown = true
        }
      } else if !pinned {
        shown = false
      }
    }
    .onChange(of: shown) { _, open in
      if !open { pinned = false }
    }
    .onDisappear { hoverTask?.cancel() }
    .popover(isPresented: $shown, arrowEdge: .bottom) {
      Text(text)
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 260, alignment: .leading)
        .padding(10)
    }
    .accessibilityLabel(loc("More information"))
    .accessibilityHint(text)
  }
}
