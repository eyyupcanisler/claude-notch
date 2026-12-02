import Foundation

/// How much ClaudeNotch may interrupt. Three levels,
/// each stronger than the one before:
///
/// - **Normal**: everything shows beside the notch and plays the user's ticked sounds.
/// - **Quiet**: only what blocks Claude (a permission request, a question, a plan to approve,
///   a wait for input) shows, as its small mark, and nothing makes a sound. Done, errors and
///   module notes wait in the panel. A Focus such as Do Not Disturb gives this by default.
/// - **Meeting**: nothing shows beside the notch and nothing makes a sound; everything waits
///   in the panel. Marks are hidden, not dropped: they come back when the meeting ends.
///
/// The panel always shows everything when the user opens it. What the app acts on is the
/// strongest of the user's own choice and the automatic ones (`AlertModes.resolve`).
public enum AlertMode: String, CaseIterable, Comparable, Sendable {
  case normal
  case quiet
  case meeting

  /// UserDefaults key of the user's own choice (app domain), a String.
  public static let defaultsKey = "alertMode"
  /// The key of the switch the modes replace (Silent mode, the band's 🔔): read once so an
  /// install that had it on starts in Quiet.
  public static let legacySilentKey = "silentMode"

  /// The stored choice; nothing stored follows the old silent mode (on: Quiet, off: Normal).
  public static func stored(_ raw: Any?, legacySilent: Any?) -> AlertMode {
    if let s = raw as? String, let mode = AlertMode(rawValue: s) { return mode }
    return (legacySilent as? Bool ?? false) ? .quiet : .normal
  }

  private var rank: Int {
    switch self {
    case .normal: return 0
    case .quiet: return 1
    case .meeting: return 2
    }
  }

  public static func < (a: AlertMode, b: AlertMode) -> Bool { a.rank < b.rank }

  /// Whether an attention of `kind` ("permission", "question", "plan", "waiting", "done",
  /// "error") shows beside the notch.
  public func shows(kind: String) -> Bool {
    switch self {
    case .normal: return true
    case .quiet: return FocusIslands.blockingKinds.contains(kind)
    case .meeting: return false
    }
  }

  /// Claude's sounds and the timer and calendar chimes may play (the user's ticks and the
  /// quiet hours still decide): only in Normal.
  public var playsSounds: Bool { self == .normal }

  /// Module notes beside the notch (calendar, battery, weather, plan usage, shelf): Normal only.
  public var showsModuleNotes: Bool { self == .normal }

  /// The wings keep to their small mark and to what blocks Claude (`WingPlanner`'s Focus
  /// rule): Quiet and Meeting.
  public var marksOnly: Bool { self != .normal }

  /// Anything at all beside the notch (items and lingering marks): not in Meeting.
  public var showsWings: Bool { self != .meeting }
}

/// Why the mode is stronger than the user's own choice.
public enum AlertReason: String, Sendable {
  /// A Focus such as Do Not Disturb (`dndMeans` decides Quiet or Meeting).
  case focus
  /// A camera is in use: Meeting.
  case camera
  /// A microphone is in use: Quiet.
  case microphone
}

/// The mode the app acts on and where it comes from.
public struct AlertState: Equatable, Sendable {
  /// What the app acts on.
  public var mode: AlertMode
  /// Set when an automatic level decides `mode` (it is at least the user's choice).
  public var reason: AlertReason?
  /// The strongest automatic level now (Normal when none): weaker choices cannot apply.
  public var floor: AlertMode

  public init(mode: AlertMode, reason: AlertReason?, floor: AlertMode) {
    self.mode = mode
    self.reason = reason
    self.floor = floor
  }
}

public enum AlertModes {
  /// What a Focus means when nothing is saved: Quiet.
  public static let dndMeansKey = "dndMeans"
  public static let dndMeansFallback = AlertMode.quiet
  /// Detect calls (microphone, camera): on when nothing is saved, the user asked for it to
  /// work without them.
  public static let detectCallsKey = "detectCalls"
  public static let detectCallsFallback = true

  /// The stored Focus choice: Quiet or Meeting (anything else, Normal included: Quiet).
  public static func dndMeans(stored: Any?) -> AlertMode {
    guard let s = stored as? String, let mode = AlertMode(rawValue: s), mode != .normal else {
      return dndMeansFallback
    }
    return mode
  }

  public static func detectCalls(stored: Any?) -> Bool {
    stored as? Bool ?? detectCallsFallback
  }

  /// The strongest of the user's `chosen` mode and the automatic ones: a Focus gives
  /// `dndMeans`; with `detectCalls`, a camera in use gives Meeting and a microphone in use
  /// gives Quiet. Equal automatic levels name the Focus first, then the camera. When the
  /// user's choice is at least as strong as every automatic level, it decides (no reason): a
  /// Quiet chosen by hand stays Quiet when the call ends, so the line must not say it ends.
  public static func resolve(
    chosen: AlertMode, focusOn: Bool, dndMeans: AlertMode, detectCalls: Bool,
    microphone: Bool, camera: Bool
  ) -> AlertState {
    var autos: [(AlertMode, AlertReason)] = []
    if focusOn { autos.append((dndMeans == .normal ? dndMeansFallback : dndMeans, .focus)) }
    if detectCalls && camera { autos.append((.meeting, .camera)) }
    if detectCalls && microphone { autos.append((.quiet, .microphone)) }
    // The first of the strongest (the order above breaks ties).
    let strongest = autos.reduce(nil as (AlertMode, AlertReason)?) { best, next in
      guard let best else { return next }
      return next.0 > best.0 ? next : best
    }
    guard let (level, reason) = strongest else {
      return AlertState(mode: chosen, reason: nil, floor: .normal)
    }
    if chosen >= level { return AlertState(mode: chosen, reason: nil, floor: level) }
    return AlertState(mode: level, reason: reason, floor: level)
  }
}

/// The line under the Mode picker in Quick settings: why the mode is what it is.
public enum ModeLine: Equatable, Sendable {
  /// An automatic level decides: "<reason>: <mode> until it ends."
  case automatic(AlertMode, AlertReason)
  /// The call that decides has stopped and only the 30 s hold keeps the mode (`CallHold`):
  /// "<device> is off now: <mode> ends within 30 s."
  case ending(AlertMode, AlertReason)
  /// Normal, inside the quiet hours: no sound until `untilHour` (0-23).
  case quietHours(untilHour: Int)
  /// The user's own choice, described.
  case describes(AlertMode)

  /// `ending`: the device of `state.reason` is held only by the 30 s hold (ignored for a
  /// Focus).
  public static func now(
    state: AlertState, quietNow: Bool, quietEnd: Int, ending: Bool = false
  ) -> ModeLine {
    if let reason = state.reason {
      return ending && reason != .focus
        ? .ending(state.mode, reason) : .automatic(state.mode, reason)
    }
    if quietNow && state.mode == .normal { return .quietHours(untilHour: quietEnd) }
    return .describes(state.mode)
  }
}

/// Microphone and camera "in use", held for `releaseDelay` after they stop, so a short gap in
/// a call (an app reopening its device, a moment between two calls) does not flicker the mode.
/// Turning on counts at once.
public struct CallHold: Equatable, Sendable {
  public static let releaseDelay: TimeInterval = 30

  /// The held values the app acts on.
  public private(set) var microphone = false
  public private(set) var camera = false
  private var microphoneOffSince: Date?
  private var cameraOffSince: Date?

  /// Held only by the hold: macOS already says it is off.
  public var microphoneEnding: Bool { microphoneOffSince != nil }
  public var cameraEnding: Bool { cameraOffSince != nil }

  public init() {}

  /// Feeds what macOS says now. Returns when to feed again so a hold can end (nil: no hold
  /// is waiting).
  public mutating func update(microphone rawMic: Bool, camera rawCamera: Bool, at t: Date) -> Date? {
    Self.step(raw: rawMic, held: &microphone, offSince: &microphoneOffSince, at: t)
    Self.step(raw: rawCamera, held: &camera, offSince: &cameraOffSince, at: t)
    return [microphoneOffSince, cameraOffSince].compactMap { $0 }
      .map { $0.addingTimeInterval(Self.releaseDelay) }.min()
  }

  private static func step(raw: Bool, held: inout Bool, offSince: inout Date?, at t: Date) {
    if raw {
      held = true
      offSince = nil
      return
    }
    guard held else { return }
    let since = offSince ?? t
    if t.timeIntervalSince(since) >= releaseDelay {
      held = false
      offSince = nil
    } else {
      offSince = since
    }
  }
}
