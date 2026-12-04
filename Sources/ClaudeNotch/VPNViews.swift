import ClaudeNotchCore
import SwiftUI

// The VPN padlock ("Latch"): a tiny lock in an ear right of the notch, and the same lock at
// 1.25x as a clasp hanging on the open panel's bottom edge. Its shackle clicks shut when the
// tunnel comes up, pops open and drains when it drops, and shakes red (the macOS
// wrong-password shake) when a connect fails. While the VPN is up the open panel looks latched:
// a jade rim, a jade glow at the bottom, the clasp and one footer line.
//
// Every one-shot is a pure function of time (`LockTimeline.pose(at:)`), started from the pose
// on screen when its moment arrives, so a moment that lands mid-way never jumps. Moments only
// reach these views in Normal (`VPNMonitor.oneShot`); in Quiet and Meeting the looks change by a
// short crossfade. Reduce Motion: crossfades between still poses only.

// MARK: - Pose

/// One frame of the padlock. The glyph box is 10 x 12.5 pt; the shackle turns about
/// (2.25, 5.5) by `swing` degrees (negative: counter-clockwise) and then rises by `lift`. The
/// three colour layers (hollow white outline, jade, the error red) are stacked, `jade` and
/// `alert` being the opacity of their layer, so a colour change is a crossfade of layers.
struct LockPose: Equatable {
  /// Shackle lift, pt (up).
  var lift: Double = 0
  /// Shackle rotation, degrees.
  var swing: Double = 0
  /// Opacity of the jade layer (closed lock, black keyhole).
  var jade: Double = 0
  /// Opacity of the error layer (red lock, black "!").
  var alert: Double = 0
  /// Squash of the whole glyph about the body's bottom centre.
  var scaleX: Double = 1
  var scaleY: Double = 1
  /// Whole glyph moved sideways (the shake), pt.
  var shakeX: Double = 0
  /// Whole glyph moved down (the slump), pt.
  var sink: Double = 0
  var opacity: Double = 1
  /// The click's ring, 0 to 1 (drawn only strictly between).
  var ring: Double = 0

  /// Closed jade lock: the VPN is up.
  static let closed = LockPose(jade: 1)
  /// Open hollow lock: connecting, or dropped in the panel.
  static let open = LockPose(lift: 3, swing: -18)
  /// Open hollow lock, sunk and dimmed: the ear just after a drop.
  static let slumped = LockPose(lift: 3, swing: -18, sink: 1.5, opacity: 0.7)
  /// Open red lock with "!": a failed connect.
  static let alert = LockPose(lift: 3, swing: -18, alert: 1)

  static var fields: [WritableKeyPath<LockPose, Double>] {
    [\.lift, \.swing, \.jade, \.alert, \.scaleX, \.scaleY, \.shakeX, \.sink, \.opacity, \.ring]
  }
}

extension VPNEarLook {
  /// The ear's still pose for this look.
  var pose: LockPose {
    switch self {
    case .locked: return .closed
    case .connecting: return .open
    case .dropped: return .slumped
    case .alert: return .alert
    }
  }

  /// The "trying the latch" loop runs (it rests after `VPNTracker.connectingLoopLimit`).
  var loops: Bool {
    if case .connecting(let looping) = self { return looping }
    return false
  }
}

extension VPNFooter.Tone {
  /// The panel clasp's still pose: it never loops (the panel is a reading surface) and never
  /// slumps.
  var claspPose: LockPose {
    switch self {
    case .connected: return .closed
    case .connecting, .dropped: return .open
    case .failed: return .alert
    }
  }
}

// MARK: - Timelines

/// The two curves of the app's motion vocabulary, as unit curves for `LockTimeline`.
enum LockCurve {
  /// Strong ease-out, cubic-bezier(0.23, 1, 0.32, 1): things arriving or settling.
  static var out: UnitCurve {
    .bezier(startControlPoint: UnitPoint(x: 0.23, y: 1), endControlPoint: UnitPoint(x: 0.32, y: 1))
  }
  /// Strong ease-in-out, cubic-bezier(0.77, 0, 0.175, 1): moving on screen (the shake, the
  /// loop's tip).
  static var inOut: UnitCurve {
    .bezier(
      startControlPoint: UnitPoint(x: 0.77, y: 0), endControlPoint: UnitPoint(x: 0.175, y: 1))
  }
}

/// A keyframed path from one pose through time: per field, a list of steps (each to a value
/// over a duration on a curve). `add(_:at:_:)` places steps at an absolute time (a hold fills
/// any gap), so several one-shots can be chained in one timeline. Pure: `pose(at:)` is the same
/// for the same time, which is what the tests sample.
struct LockTimeline {
  struct Step {
    /// nil: hold the value reached so far.
    var to: Double?
    var duration: Double
    var curve: UnitCurve

    static func to(_ value: Double, _ duration: Double, _ curve: UnitCurve = LockCurve.out) -> Step {
      Step(to: value, duration: duration, curve: curve)
    }
  }

  private struct Track {
    let field: WritableKeyPath<LockPose, Double>
    var steps: [Step]
    var length: Double { steps.reduce(0) { $0 + $1.duration } }
  }

  let start: LockPose
  private var tracks: [Track] = []
  private var minimum: Double = 0

  /// A timeline from the pose on screen. A ring caught mid-way vanishes at once (it never
  /// shrinks back).
  init(from start: LockPose) {
    self.start = start
    if start.ring != 0 { add(\.ring, [.to(0, 0)]) }
  }

  var duration: Double { max(minimum, tracks.map(\.length).max() ?? 0) }

  /// How long something moves (a `hold(until:)` rest after it does not count).
  var moving: Double { tracks.map(\.length).max() ?? 0 }

  /// Appends `steps` to `field`'s track, starting at `time` (or where the track ends, if later).
  mutating func add(
    _ field: WritableKeyPath<LockPose, Double>, at time: Double = 0, _ steps: [Step]
  ) {
    var index = tracks.firstIndex { $0.field == field }
    if index == nil {
      tracks.append(Track(field: field, steps: []))
      index = tracks.count - 1
    }
    guard let i = index else { return }
    let end = tracks[i].length
    if time > end + 1e-9 {
      tracks[i].steps.append(Step(to: nil, duration: time - end, curve: .linear))
    }
    tracks[i].steps += steps
  }

  /// The timeline lasts at least until `time` (a rest before what follows).
  mutating func hold(until time: Double) {
    minimum = max(minimum, time)
  }

  /// The pose `t` seconds in (before 0: the start; after the end: the last values).
  func pose(at t: Double) -> LockPose {
    var pose = start
    for track in tracks {
      var value = start[keyPath: track.field]
      var left = max(0, t)
      for step in track.steps {
        let target = step.to ?? value
        if left < step.duration {
          value += (target - value) * step.curve.value(at: left / step.duration)
          left = -1
          break
        }
        value = target
        left -= step.duration
      }
      pose[keyPath: track.field] = value
    }
    return pose
  }

  /// Where it ends (every track at its last value).
  var end: LockPose { pose(at: duration + 1) }
}

/// The padlock's moments, with the timings of the "Latch" design (seconds).
enum LockMoves {
  /// The lock fading in (scale 0.9 to 1) when its ear appears with a moment.
  static let enterDuration = 0.2
  /// The connecting loop starts this long after the lock appears.
  static let loopDelay = 0.4
  /// The click (or the shake) starts this long after the lock appears.
  static let afterEntry = 0.18
  /// "Trying the latch": one tip toward closed every 2.4 s (the status line's needs-you
  /// breathing has the same cycle).
  static let loopPeriod = 2.4
  /// The click's impact (the shackle reaches the latch), from its start.
  static let impact = 0.242
  /// The latch drop, sampled every 20 ms from a spring (response 0.20, damping 0.55): it
  /// crosses the latch at 242 ms, overshoots 0.48 pt into the body, settles by 360 ms.
  static let dropLift: [Double] = [3.22, 2.04, 0.88, 0.06, -0.37, -0.48, -0.40, -0.26, -0.11, 0]
  /// The seal-break pop, sampled every 40 ms (the last after 60 ms) from a spring (response
  /// 0.28, damping 0.60).
  static let popLift: [Double] = [0.82, 2.1, 2.96, 3.27, 3.25, 3.13]
  /// The macOS wrong-password shake after its 60 ms wait: (x pt, segment seconds).
  static let shake: [(Double, Double)] = [
    (-2.5, 0.06), (2.5, 0.07), (-2, 0.07), (2, 0.07), (-1.2, 0.07), (1.2, 0.07), (0, 0.11),
  ]

  /// Every field to `to` over `duration` on the strong ease-out.
  static func settle(from: LockPose, to: LockPose, duration: Double = 0.2) -> LockTimeline {
    var t = LockTimeline(from: from)
    for field in LockPose.fields where field != \LockPose.ring {
      t.add(field, [.to(to[keyPath: field], duration)])
    }
    return t
  }

  /// The lock appearing in `pose`: opacity 0 to 1 and scale 0.9 to 1 about the body's bottom
  /// centre, 200 ms ease-out.
  static func enter(_ pose: LockPose) -> LockTimeline {
    var from = pose
    from.scaleX = 0.9
    from.scaleY = 0.9
    from.opacity = 0
    var t = LockTimeline(from: from)
    t.add(\.scaleX, [.to(pose.scaleX, enterDuration)])
    t.add(\.scaleY, [.to(pose.scaleY, enterDuration)])
    t.add(\.opacity, [.to(pose.opacity, enterDuration)])
    return t
  }

  /// CONNECTED, "the click" (662 ms from `d0`): the shackle lines up over the holes (a small
  /// wind-up), drops shut on a spring, the body squashes at the impact while the jade seals it,
  /// and a jade ring spreads once. `entering`: the lock is fading in meanwhile (its own entry
  /// owns the opacity).
  static func click(_ t: inout LockTimeline, at d0: Double, entering: Bool, ring: Bool) {
    t.add(\.swing, at: d0, [.to(0, 0.16)])
    t.add(\.lift, at: d0, [.to(3.8, 0.16)] + dropLift.map { .to($0, 0.02, .linear) })
    if !entering {
      t.add(\.sink, at: d0, [.to(0, 0.16)])
      t.add(\.opacity, at: d0, [.to(1, 0.16)])
    }
    t.add(\.shakeX, at: d0, [.to(0, 0.16)])
    t.add(\.alert, at: d0, [.to(0, 0.12)])
    let hit = d0 + impact
    t.add(\.scaleX, at: hit, [.to(1.08, 0.04), .to(0.98, 0.1, LockCurve.inOut), .to(1, 0.12)])
    t.add(\.scaleY, at: hit, [.to(0.86, 0.04), .to(1.03, 0.1, LockCurve.inOut), .to(1, 0.12)])
    t.add(\.jade, at: hit, [.to(1, 0.12)])
    if ring {
      t.add(\.ring, at: hit, [.to(1, 0.42), .to(0, 0)])
    }
  }

  /// DROPPED, "the seal breaks" (from `d0`): a push down (60 ms), the shackle pops open on a
  /// spring (to 360 ms) while the jade drains (60 to 260 ms); `slump`: then the whole lock
  /// sinks 1.5 pt and dims to 0.7 (360 to 760 ms). No red: a drop often recovers by itself.
  static func pop(_ t: inout LockTimeline, at d0: Double, slump: Bool) {
    // The swing follows the lift (0 at the push, -18 at rest, about -19.4 at the overshoot).
    func swing(_ lift: Double) -> Double { -18 * (lift + 0.4) / 3.4 }
    let samples = popLift.map { ($0, 0.04) } + [(3.0, 0.06)]
    t.add(\.lift, at: d0, [.to(-0.4, 0.06)] + samples.map { .to($0.0, $0.1, .linear) })
    t.add(\.swing, at: d0, [.to(0, 0.06)] + samples.map { .to(swing($0.0), $0.1, .linear) })
    t.add(\.jade, at: d0 + 0.06, [.to(0, 0.2)])
    t.add(\.alert, at: d0, [.to(0, 0.12)])
    t.add(\.scaleX, at: d0, [.to(1, 0.12)])
    t.add(\.scaleY, at: d0, [.to(1, 0.12)])
    t.add(\.shakeX, at: d0, [.to(0, 0.12)])
    if slump {
      t.add(\.sink, at: d0 + 0.36, [.to(1.5, 0.4)])
      t.add(\.opacity, at: d0 + 0.36, [.to(0.7, 0.4)])
    } else {
      t.add(\.sink, at: d0, [.to(0, 0.2)])
      t.add(\.opacity, at: d0, [.to(1, 0.2)])
    }
  }

  /// FAILED, "rejected" (580 ms from `d0`): the lock turns the error colour with a "!" (120
  /// ms) and does the macOS wrong-password shake (60 to 580 ms), the shackle open.
  static func reject(_ t: inout LockTimeline, at d0: Double) {
    t.add(\.alert, at: d0, [.to(1, 0.12)])
    t.add(\.jade, at: d0, [.to(0, 0.12)])
    t.add(\.lift, at: d0, [.to(3, 0.12)])
    t.add(\.swing, at: d0, [.to(-18, 0.12)])
    t.add(\.scaleX, at: d0, [.to(1, 0.12)])
    t.add(\.scaleY, at: d0, [.to(1, 0.12)])
    t.add(\.sink, at: d0, [.to(0, 0.12)])
    t.add(\.opacity, at: d0, [.to(1, 0.12)])
    t.add(\.shakeX, at: d0 + 0.06, shake.map { .to($0.0, $0.1, LockCurve.inOut) })
  }

  /// CONNECTING, "trying the latch", one 2.4 s cycle from `from` (the open lock): the shackle
  /// tips toward closed (240 ms) and back (400 ms), then rests. Only the shackle moves.
  static func loop(from: LockPose) -> LockTimeline {
    var t = LockTimeline(from: from)
    t.add(\.swing, [.to(-9, 0.24, LockCurve.inOut), .to(-18, 0.4)])
    t.add(\.lift, [.to(2.2, 0.24, LockCurve.inOut), .to(3, 0.4)])
    t.hold(until: loopPeriod)
    return t
  }

  /// A frame or two of slack after the loop's tip before its frames pause.
  static let restSlack = 0.05

  /// `e` seconds into a motion whose loop starts after `lead` seconds and moves for `moving`
  /// of each `loopPeriod`: the seconds left until the next tip when the loop is resting now,
  /// else nil.
  static func loopRest(at e: Double, lead: Double, moving: Double) -> Double? {
    guard e >= lead else { return nil }
    let phase = (e - lead).truncatingRemainder(dividingBy: loopPeriod)
    return phase >= moving + restSlack ? loopPeriod - phase : nil
  }

  /// The seconds until the loop's next rest begins (`loopRest`), from a moment it moves.
  static func untilLoopRest(at e: Double, lead: Double, moving: Double) -> Double {
    guard e >= lead else { return lead - e + moving + restSlack }
    let phase = (e - lead).truncatingRemainder(dividingBy: loopPeriod)
    return moving + restSlack - phase
  }

  /// What a moment plays from the pose on screen: its timeline, and the loop that follows it
  /// (connecting, when `looping`). `entering`: the lock's ear only now appears.
  static func moment(
    _ moment: VPNMoment, from: LockPose, entering: Bool, looping: Bool, slump: Bool, ring: Bool
  ) -> (timeline: LockTimeline, loop: LockTimeline?) {
    let closed = !entering && from.jade > 0.5
    switch moment {
    case .connecting:
      var t: LockTimeline
      if entering {
        t = enter(.open)
        t.hold(until: loopDelay)
      } else if closed {
        // From the closed lock (a reconnect while a drop was still settling): break the seal.
        t = LockTimeline(from: from)
        pop(&t, at: 0, slump: false)
      } else {
        // From the slumped or the red lock: back to the open hollow lock.
        t = settle(from: from, to: .open)
      }
      return (t, looping ? loop(from: t.end) : nil)
    case .connected:
      if entering {
        var t = enter(.open)
        click(&t, at: afterEntry, entering: true, ring: ring)
        return (t, nil)
      }
      var t = LockTimeline(from: from)
      click(&t, at: 0, entering: false, ring: ring)
      return (t, nil)
    case .dropped:
      var t = entering ? enter(.closed) : LockTimeline(from: from)
      pop(&t, at: 0, slump: slump)
      return (t, nil)
    case .failed:
      var t = entering ? enter(.open) : LockTimeline(from: from)
      var at = entering ? afterEntry : 0
      if closed {
        // The lock was shut: break the seal first (the drop's first 360 ms), then reject.
        pop(&t, at: 0, slump: false)
        at = 0.36
      }
      reject(&t, at: at)
      return (t, nil)
    }
  }
}

// MARK: - Drawing

/// The padlock's geometry in its 10 x 12.5 pt box (origin top-left), on a 0.25 pt grid.
enum LockGeometry {
  static let width: CGFloat = 10
  static let height: CGFloat = 12.5
  /// Room around the box for the lifted shackle, the shake, the squash and the ring.
  static let pad: CGFloat = 7
  static var canvasWidth: CGFloat { width + pad * 2 }
  static var canvasHeight: CGFloat { height + pad * 2 }
  /// The body's bottom centre (the squash's anchor), in the canvas.
  static var squashAnchor: UnitPoint {
    UnitPoint(x: (pad + 5) / canvasWidth, y: (pad + height) / canvasHeight)
  }

  static let body = CGRect(x: 0.5, y: 5.5, width: 9, height: 7)
  /// The shackle turns about this point (the long left leg's top inside the body).
  static let pivot = CGPoint(x: 2.25, y: 5.5)

  /// The shackle's centreline: the long left leg (hidden by the body), the arc (centre
  /// (5, 3.5), radius 2.75), the short right leg into its hole.
  static var shackle: Path {
    var p = Path()
    p.move(to: CGPoint(x: 2.25, y: 9))
    p.addLine(to: CGPoint(x: 2.25, y: 3.5))
    p.addRelativeArc(
      center: CGPoint(x: 5, y: 3.5), radius: 2.75, startAngle: .degrees(180), delta: .degrees(180))
    p.addLine(to: CGPoint(x: 7.75, y: 6.5))
    return p
  }

  /// The closed lock's keyhole: a 2 pt circle and a 1 x 2 pt slot.
  static var keyhole: Path {
    var p = Path(ellipseIn: CGRect(x: 4, y: 7.4, width: 2, height: 2))
    p.addPath(Path(roundedRect: CGRect(x: 4.5, y: 8.9, width: 1, height: 2), cornerRadius: 0.5))
    return p
  }

  /// The failed lock's "!": a 1.2 x 3 pt bar and a 1.2 pt dot.
  static var bang: Path {
    var p = Path(roundedRect: CGRect(x: 4.4, y: 7, width: 1.2, height: 3), cornerRadius: 0.6)
    p.addPath(Path(ellipseIn: CGRect(x: 4.4, y: 10.5, width: 1.2, height: 1.2)))
    return p
  }

  /// The open hollow lock's keyhole dot.
  static var dot: Path { Path(ellipseIn: CGRect(x: 4.2, y: 7.8, width: 1.6, height: 1.6)) }

  enum Layer {
    /// White 0.62 outline (the band's secondary colour) on a black body, a dot for a keyhole.
    case hollow
    /// Jade, with the black keyhole.
    case jade
    /// The palette's error colour, with a black "!".
    case alert
  }

  /// Draws one colour layer of the lock, the shackle placed by `lift` and `swing`.
  static func draw(
    _ layer: Layer, lift: Double, swing: Double, error: Color, scale: CGFloat,
    in ctx: inout GraphicsContext
  ) {
    ctx.scaleBy(x: scale, y: scale)
    ctx.translateBy(x: pad, y: pad)
    let ink: Color
    let fill: Color
    switch layer {
    case .hollow:
      ink = NotchTheme.bandSecondary
      fill = .black
    case .jade:
      ink = NotchTheme.vpnJade
      fill = NotchTheme.vpnJade
    case .alert:
      ink = error
      fill = error
    }
    // The shackle first: the body hides its legs.
    var s = ctx
    s.translateBy(x: 0, y: -lift)
    s.translateBy(x: pivot.x, y: pivot.y)
    s.rotate(by: .degrees(swing))
    s.translateBy(x: -pivot.x, y: -pivot.y)
    s.stroke(shackle, with: .color(ink), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
    ctx.fill(
      RoundedRectangle(cornerRadius: 2, style: .continuous).path(in: body), with: .color(fill))
    switch layer {
    case .hollow:
      ctx.stroke(
        RoundedRectangle(cornerRadius: 1.4, style: .continuous)
          .path(in: body.insetBy(dx: 0.625, dy: 0.625)),
        with: .color(ink), lineWidth: 1.25)
      ctx.fill(dot, with: .color(ink))
    case .jade:
      ctx.fill(keyhole, with: .color(.black))
    case .alert:
      ctx.fill(bang, with: .color(.black))
    }
  }
}

private struct LockLayerView: View {
  let layer: LockGeometry.Layer
  let lift: Double
  let swing: Double
  let error: Color
  let scale: CGFloat

  var body: some View {
    let (layer, lift, swing, error, scale) = (layer, lift, swing, error, scale)
    Canvas { ctx, _ in
      LockGeometry.draw(layer, lift: lift, swing: swing, error: error, scale: scale, in: &ctx)
    }
    .frame(
      width: LockGeometry.canvasWidth * scale, height: LockGeometry.canvasHeight * scale)
  }
}

/// The padlock drawn in one pose, in a canvas `LockGeometry.pad` larger than the glyph box on
/// every side (lay it out with `Padlock`, which keeps the box's own size).
struct PadlockGlyph: View {
  let pose: LockPose
  var scale: CGFloat = 1
  /// The click's ring (the ear only: in the panel it would spill past the panel's edge).
  var ring = false
  @Environment(\.notchTheme) private var theme

  var body: some View {
    let s = scale
    let pad = LockGeometry.pad
    ZStack {
      if ring, pose.ring > 0, pose.ring < 1 {
        let d = (10 + 10 * pose.ring) * s
        Circle()
          .stroke(NotchTheme.vpnJade, lineWidth: 1)
          .frame(width: d, height: d)
          .position(x: (pad + 5) * s, y: (pad + 9) * s)
          .opacity(0.6 * (1 - pose.ring))
      }
      ZStack {
        LockLayerView(layer: .hollow, lift: pose.lift, swing: pose.swing, error: theme.error, scale: s)
        LockLayerView(layer: .jade, lift: pose.lift, swing: pose.swing, error: theme.error, scale: s)
          .opacity(min(1, max(0, pose.jade)))
        LockLayerView(layer: .alert, lift: pose.lift, swing: pose.swing, error: theme.error, scale: s)
          .opacity(min(1, max(0, pose.alert)))
      }
      .scaleEffect(x: pose.scaleX, y: pose.scaleY, anchor: LockGeometry.squashAnchor)
      .offset(x: pose.shakeX * s, y: pose.sink * s)
      .opacity(min(1, max(0, pose.opacity)))
    }
    .frame(width: LockGeometry.canvasWidth * s, height: LockGeometry.canvasHeight * s)
  }
}

// MARK: - The animated padlock

/// What the padlock is doing: a timeline (and the loop after it), or a crossfade between two
/// still poses (Reduce Motion, and quiet changes with no moment).
struct LockMotion {
  enum Kind {
    case timeline(LockTimeline, loop: LockTimeline?)
    case fade(from: LockPose, to: LockPose, duration: Double, curve: UnitCurve)
  }

  let id: Int
  let start: Date
  let kind: Kind

  /// How long it runs (nil: until replaced, a loop).
  var duration: Double? {
    switch kind {
    case .timeline(let t, let loop): return loop == nil ? t.duration : nil
    case .fade(_, _, let d, _): return d
    }
  }

  /// The pose at `date` (for a crossfade, the nearer of its two poses).
  func pose(at date: Date) -> LockPose {
    let e = date.timeIntervalSince(start)
    switch kind {
    case .timeline(let t, let loop):
      guard let loop, e >= t.duration else { return t.pose(at: e) }
      return loop.pose(at: (e - t.duration).truncatingRemainder(dividingBy: LockMoves.loopPeriod))
    case .fade(let from, let to, let d, let curve):
      return curve.value(at: min(1, max(0, e / d))) < 0.5 ? from : to
    }
  }
}

/// The padlock at rest in `rest`, playing `shot`'s moment when it arrives (and when it appears
/// together with a fresh one), looping while `looping`. A change of `rest` with no moment
/// (another mode, the panel's state, the loop resting after 60 s) crossfades. Lays out at the
/// glyph box's size times `scale`; the drawing reaches past it.
struct Padlock: View {
  let rest: LockPose
  var looping = false
  var shot: VPNOneShot?
  /// The drop ends sunk and dimmed (the ear; the panel's clasp just opens).
  var slumpOnDrop = true
  var ring = true
  var scale: CGFloat = 1

  /// A moment older than this when the lock appears is not played (the ear coming back after
  /// the panel closed, or after the wings' text).
  static let fresh: TimeInterval = 1

  @State private var shown: LockPose
  @State private var motion: LockMotion?
  @State private var playedID: Int?
  @State private var nextID = 0
  /// A loop is between its tips: nothing moves, so no frames are drawn.
  @State private var resting = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(
    rest: LockPose, looping: Bool = false, shot: VPNOneShot? = nil, slumpOnDrop: Bool = true,
    ring: Bool = true, scale: CGFloat = 1
  ) {
    self.rest = rest
    self.looping = looping
    self.shot = shot
    self.slumpOnDrop = slumpOnDrop
    self.ring = ring
    self.scale = scale
    _shown = State(initialValue: rest)
  }

  private struct Key: Equatable {
    var shot: Int?
    var rest: LockPose
    var looping: Bool
  }

  var body: some View {
    Color.clear
      .frame(width: LockGeometry.width * scale, height: LockGeometry.height * scale)
      .overlay {
        // Frames only while something moves; a still lock (or a loop between its tips) draws
        // once.
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: motion == nil || resting)) {
          context in
          frame(at: context.date)
        }
        .allowsHitTesting(false)
      }
      .onAppear(perform: appear)
      .onChange(of: Key(shot: shot?.id, rest: rest, looping: looping)) { old, new in
        change(from: old, to: new)
      }
      .task(id: motion?.id) { await finish() }
  }

  @ViewBuilder
  private func frame(at date: Date) -> some View {
    if let motion, case .fade(let from, let to, let d, let curve) = motion.kind {
      let p = curve.value(at: min(1, max(0, date.timeIntervalSince(motion.start) / d)))
      ZStack {
        PadlockGlyph(pose: from, scale: scale).opacity(1 - p)
        PadlockGlyph(pose: to, scale: scale).opacity(p)
      }
    } else {
      PadlockGlyph(pose: motion?.pose(at: date) ?? shown, scale: scale, ring: ring)
    }
  }

  private func appear() {
    if let shot, shot.id != playedID, Date().timeIntervalSince(shot.at) < Self.fresh {
      play(shot, from: rest, entering: true)
    } else if looping, !reduceMotion, motion == nil {
      // Back on screen while a connect still runs: the loop goes on.
      run(.timeline(LockTimeline(from: shown), loop: LockMoves.loop(from: shown)))
    }
  }

  private func change(from old: Key, to new: Key) {
    let now = Date()
    let from = motion?.pose(at: now) ?? shown
    shown = new.rest
    if new.shot != old.shot, let shot, shot.id != playedID {
      play(shot, from: from, entering: false)
      return
    }
    if reduceMotion {
      if from != new.rest { fade(from: from, to: new.rest) }
      return
    }
    if new.looping, new.rest == old.rest {
      if !old.looping { run(.timeline(LockTimeline(from: from), loop: LockMoves.loop(from: from))) }
      return
    }
    if old.looping, !new.looping, old.rest == new.rest {
      // The loop's safety stop: back to its rest pose, then still.
      run(.timeline(LockMoves.settle(from: from, to: new.rest), loop: nil))
      return
    }
    if from != new.rest || motion != nil { fade(from: from, to: new.rest) }
  }

  private func play(_ shot: VPNOneShot, from: LockPose, entering: Bool) {
    playedID = shot.id
    if reduceMotion {
      // No movement: a 200 ms crossfade to the new look (the ear's own entry is a fade).
      if entering {
        motion = nil
      } else {
        fade(from: from, to: rest, duration: 0.2, curve: LockCurve.out)
      }
      return
    }
    let plan = LockMoves.moment(
      shot.moment, from: from, entering: entering, looping: looping, slump: slumpOnDrop,
      ring: ring)
    run(.timeline(plan.timeline, loop: plan.loop))
  }

  /// A crossfade between two still poses (`Motion.crossfade` by default: ease-out, 160 ms).
  private func fade(
    from: LockPose, to: LockPose, duration: Double = 0.16, curve: UnitCurve = .easeOut
  ) {
    run(.fade(from: from, to: to, duration: duration, curve: curve))
  }

  private func run(_ kind: LockMotion.Kind) {
    nextID += 1
    motion = LockMotion(id: nextID, start: Date(), kind: kind)
  }

  /// Ends a finished motion, so the timeline view pauses on the still pose. A loop never
  /// ends: its frames pause while it rests between tips.
  private func finish() async {
    resting = false
    guard let m = motion else { return }
    guard let d = m.duration else {
      await restBetweenTips(m)
      return
    }
    let wait = m.start.addingTimeInterval(d).timeIntervalSinceNow
    if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
    guard !Task.isCancelled, motion?.id == m.id else { return }
    motion = nil
  }

  /// The loop's tip moves for about 0.64 s of each 2.4 s cycle; for the rest of it the lock is
  /// still, so the frames pause until the next tip (`LockMoves.loopRest`).
  private func restBetweenTips(_ m: LockMotion) async {
    guard case .timeline(let lead, let loop?) = m.kind else { return }
    while !Task.isCancelled, motion?.id == m.id {
      let e = Date().timeIntervalSince(m.start)
      let wait: Double
      if let rest = LockMoves.loopRest(at: e, lead: lead.duration, moving: loop.moving) {
        resting = true
        wait = rest
      } else {
        resting = false
        wait = LockMoves.untilLoopRest(at: e, lead: lead.duration, moving: loop.moving)
      }
      try? await Task.sleep(for: .seconds(max(0.01, wait)))
    }
  }
}

// MARK: - The ear

/// The lock ear right of the notch: a black ear at the notch's height, 22 pt visible plus the
/// part reaching under its inner neighbour (so no seam shows), its outer-bottom corner rounded.
/// The lock sits centred in the visible part, 1 pt below the middle (as Spotify's glyphs do).
/// It never tucks, like the timer's ear on the same side: a thinner ear would leave part of
/// the lock under the camera housing, where the screen has no pixels, and cut it in half.
struct VPNLockEar: View {
  let look: VPNEarLook
  let shot: VPNOneShot?
  let height: CGFloat
  /// The footer's line without the name ("VPN connected · since 09:41").
  let label: String

  /// Visible width.
  static let width: CGFloat = 22

  var body: some View {
    let shape = UnevenRoundedRectangle(bottomTrailingRadius: 9, style: .continuous)
    Padlock(rest: look.pose, looping: look.loops, shot: shot, slumpOnDrop: true, ring: true)
      .offset(y: 1)
      .frame(width: Self.width, height: height)
      .padding(.leading, SpotifyEars.overlap)
      .background(Color.black)
      // The click's ring stays inside the ear (nothing spills into the menu bar).
      .clipShape(shape)
      .contentShape(Rectangle())
      .accessibilityElement()
      .accessibilityLabel(label)
      .accessibilityAddTraits(.isButton)
  }
}

// MARK: - The latched panel

/// Timings of the panel's VPN parts while it is open.
enum VPNPanelLook {
  /// Rim and glow arriving (the VPN came up while the panel was open).
  static let rimIn = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.24)
  /// Rim and glow leaving: faster than they came.
  static let rimOut = Animation.easeOut(duration: 0.16)
  /// The footer line's box: its bottom this far above the panel's bottom edge.
  static let footerBottom: CGFloat = 12
  static let footerHeight: CGFloat = 16
  /// The body's bottom padding while the footer shows (room for the line and the clasp).
  static let bodyBottom: CGFloat = 32
}

/// The jade glow under the rows while the VPN is up: an ellipse (170 x 60 pt radii) centred on
/// the panel's bottom edge, 0.16 jade fading to nothing. Lay it out in the window's frame.
struct VPNPanelGlow: View {
  /// The middle of the panel's bottom edge, in the window.
  let center: CGPoint

  var body: some View {
    EllipticalGradient(
      colors: [NotchTheme.vpnJade.opacity(0.16), NotchTheme.vpnJade.opacity(0)],
      center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5
    )
    .frame(width: 340, height: 120)
    .position(center)
  }
}

/// The jade rim while the VPN is up: 1 pt inside the island's sides and bottom, clear in the
/// band, 0.45 jade 48 pt under it, 0.70 at the bottom edge.
struct VPNPanelRim: View {
  let shape: IslandShape
  /// The panel's band height (no line there).
  let band: CGFloat
  /// The island's height (its bottom edge).
  let height: CGFloat
  /// The height of the frame the shape is drawn in (the window's).
  let frameHeight: CGFloat

  var body: some View {
    let h = max(1, frameHeight)
    let bottom = min(1, max(0, height / h))
    let top = min(bottom, max(0, band / h))
    let middle = min(bottom, max(top, (band + 48) / h))
    // A 2 pt stroke of the outline clipped to it: 1 pt shows, inside the edge.
    shape
      .stroke(
        LinearGradient(
          stops: [
            .init(color: NotchTheme.vpnJade.opacity(0), location: top),
            .init(color: NotchTheme.vpnJade.opacity(0.45), location: middle),
            .init(color: NotchTheme.vpnJade.opacity(0.7), location: bottom),
          ], startPoint: .top, endPoint: .bottom),
        lineWidth: 2
      )
      .clipShape(shape)
  }
}

/// The footer's text: the lead in the tone's colour, then " · " and each detail in tertiary,
/// digits monospaced, one line with a tail ellipsis.
struct VPNFooterLine: View {
  let footer: VPNFooter
  @Environment(\.notchTheme) private var theme

  var body: some View {
    let details = footer.details.map { " · " + $0 }.joined()
    (Text(footer.lead)
      .font(.system(size: 11, weight: leadWeight))
      .foregroundStyle(leadColor)
      + Text(details)
      .font(.system(size: 11))
      .foregroundStyle(theme.tertiary))
      .monospacedDigit()
      .lineLimit(1)
      .truncationMode(.tail)
  }

  private var leadColor: Color {
    switch footer.tone {
    case .connected: return NotchTheme.vpnJade
    case .connecting: return NotchTheme.bandSecondary
    case .failed: return theme.error
    case .dropped: return theme.tertiary
    }
  }

  private var leadWeight: Font.Weight {
    switch footer.tone {
    case .connected, .failed: return .semibold
    case .connecting, .dropped: return .regular
    }
  }
}

/// The footer line under the panel's rows: "VPN connected · since 09:41". A click shows which
/// VPN it is (name, address) and hides it again. While connecting, the count ticks once a
/// second (this line only, and only while `ticking`: the panel's list is on screen).
struct VPNPanelFooter: View {
  let modules: ModuleCenter
  let ui: NotchUIState
  /// The line is on screen (laid out but unseen otherwise): only then does the count tick.
  let ticking: Bool

  var body: some View {
    let tone = modules.vpnFooter(revealed: false)?.tone
    Button {
      ui.vpnRevealed.toggle()
    } label: {
      Group {
        if ticking, tone == .connecting {
          TimelineView(.periodic(from: .now, by: 1)) { context in line(at: context.date) }
        } else {
          line(at: modules.vpn.now)
        }
      }
      .frame(maxWidth: .infinity)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityHint(loc("Show which VPN"))
  }

  @ViewBuilder
  private func line(at date: Date) -> some View {
    if let footer = VPNFooter.make(modules.vpn.status, revealed: ui.vpnRevealed, at: date) {
      VPNFooterLine(footer: footer)
    }
  }
}

/// The clasp: the panel's padlock at 1.25x hanging on its bottom edge like a lock on a case
/// (its body's top 2 pt above the edge). It plays the ear's moments in Normal (no ring, no
/// slump, no loop) and crossfades otherwise. A click shows which VPN it is.
struct VPNClasp: View {
  let tone: VPNFooter.Tone
  let shot: VPNOneShot?

  static let scale: CGFloat = 1.25
  /// The glyph box's top above the panel's bottom edge: 2 pt plus the shackle's 5.5 pt.
  static let rise: CGFloat = 2 + LockGeometry.body.minY * scale

  var body: some View {
    Padlock(rest: tone.claspPose, shot: shot, slumpOnDrop: false, ring: false, scale: Self.scale)
      .contentShape(Rectangle())
      .accessibilityElement()
      .accessibilityLabel(loc("Show which VPN"))
      .accessibilityAddTraits(.isButton)
  }
}
