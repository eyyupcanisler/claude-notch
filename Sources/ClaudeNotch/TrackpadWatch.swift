import AppKit
import ClaudeNotchCore

/// Notices a finger landing on the trackpad, with no click and no movement, so a waiting timer
/// alarm can answer it with pulses (`TimerAlarm`). Only Apple's private MultitouchSupport
/// framework reports a resting finger (no public API does; BetterTouchTool uses the same one).
/// It is loaded at run time: if it is missing or has changed, `start` returns false and the
/// alarm stays visual. It runs only while an alarm waits, never all the time.
/// Measured on the user's Mac (2026-11-26): every touch-down and lift arrives within
/// milliseconds, also with the display asleep, with no permission prompt.
@MainActor
final class TrackpadWatch {
  /// A finger landed (the count went from 0 to more). Called on the main actor.
  var onTouchDown: (() -> Void)?
  private(set) var running = false
  private var devices: [AnyObject] = []

  /// (device, contact frames, finger count, timestamp, frame number).
  private typealias ContactCallback = @convention(c) (
    UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32
  ) -> Int32
  private typealias CreateList = @convention(c) () -> Unmanaged<CFTypeRef>?
  private typealias Register = @convention(c) (UnsafeMutableRawPointer, ContactCallback) -> Void
  private typealias Start = @convention(c) (UnsafeMutableRawPointer, Int32) -> Int32
  private typealias Stop = @convention(c) (UnsafeMutableRawPointer) -> Int32

  private struct API {
    let createList: CreateList
    let register: Register
    let unregister: Register
    let start: Start
    let stop: Stop
  }

  private static let api: API? = {
    let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
    guard let lib = dlopen(path, RTLD_NOW),
      let c = dlsym(lib, "MTDeviceCreateList"),
      let r = dlsym(lib, "MTRegisterContactFrameCallback"),
      let u = dlsym(lib, "MTUnregisterContactFrameCallback"),
      let s = dlsym(lib, "MTDeviceStart"),
      let t = dlsym(lib, "MTDeviceStop")
    else { return nil }
    return API(
      createList: unsafeBitCast(c, to: CreateList.self),
      register: unsafeBitCast(r, to: Register.self),
      unregister: unsafeBitCast(u, to: Register.self),
      start: unsafeBitCast(s, to: Start.self),
      stop: unsafeBitCast(t, to: Stop.self))
  }()

  /// The one watch the C callback reports to (a C function pointer cannot capture it).
  private static weak var current: TrackpadWatch?
  /// Finger count of each device's last frame (by device address): a frame of another device
  /// (a Magic Mouse, a Touch Bar) must not make a resting finger look like a new touch.
  /// Written on the framework's callback thread(s), so behind a lock.
  nonisolated(unsafe) private static var lastFingers: [Int: Int32] = [:]
  private static let lock = NSLock()

  private static let callback: ContactCallback = { device, _, fingers, _, _ in
    let key = Int(bitPattern: device)
    TrackpadWatch.lock.lock()
    let landed = fingers > 0 && (TrackpadWatch.lastFingers[key] ?? 0) == 0
    TrackpadWatch.lastFingers[key] = fingers
    TrackpadWatch.lock.unlock()
    if landed {
      DispatchQueue.main.async {
        MainActor.assumeIsolated { TrackpadWatch.current?.onTouchDown?() }
      }
    }
    return 0
  }

  /// Starts watching every multitouch device; false when the framework is not usable.
  @discardableResult
  func start() -> Bool {
    guard !running else { return true }
    // Check the returned object really is an array: a changed private framework must mean
    // "visual alarm only", never a crash.
    guard let api = Self.api, let made = api.createList()?.takeRetainedValue(),
      CFGetTypeID(made) == CFArrayGetTypeID(), let list = made as? [AnyObject], !list.isEmpty
    else { return false }
    Self.current = self
    Self.lock.lock()
    Self.lastFingers = [:]
    Self.lock.unlock()
    for device in list {
      let ref = Unmanaged.passUnretained(device).toOpaque()
      api.register(ref, Self.callback)
      _ = api.start(ref, 0)
    }
    devices = list
    running = true
    return true
  }

  func stop() {
    guard running, let api = Self.api else { return }
    for device in devices {
      let ref = Unmanaged.passUnretained(device).toOpaque()
      api.unregister(ref, Self.callback)
      _ = api.stop(ref)
    }
    devices = []
    running = false
    if Self.current === self { Self.current = nil }
  }
}

/// Trackpad pulses (Force Touch trackpads; felt only under a touching finger).
@MainActor
enum TrackpadPulse {
  /// `count` pulses `gap` seconds apart, the first after `delay`.
  static func play(
    count: Int = TimerAlarm.answerPulses, gap: TimeInterval = TimerAlarm.pulseGap,
    delay: TimeInterval = TimerAlarm.firstPulseDelay
  ) {
    let performer = NSHapticFeedbackManager.defaultPerformer
    for i in 0..<count {
      DispatchQueue.main.asyncAfter(deadline: .now() + delay + gap * Double(i)) {
        performer.perform(.levelChange, performanceTime: .now)
      }
    }
  }
}
