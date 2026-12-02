import AppKit
import ClaudeNotchCore
import Darwin
import CoreAudio
import CoreMediaIO
import Foundation

/// Detect calls (`AlertModes`): follows whether any app uses a microphone or a camera, the
/// same thing the orange and green dots in the menu bar show, and reports it held 30 s after
/// it stops (`CallHold`). It only asks macOS whether the devices are in use: it opens no
/// device, records nothing and needs no permission.
///
/// - Microphone: an app's audio process reads input (`kAudioProcessPropertyIsRunningInput`,
///   macOS 14). Per app, not per device, so playback through a headset that also has a
///   microphone never counts. This app and dictation apps (`DictationApps`: Superwhisper,
///   Claude Code's voice input...) are left out.
/// - Camera: a camera device runs somewhere (`kCMIODevicePropertyDeviceIsRunningSomewhere`).
///
/// macOS tells about changes (measured 2026-12-02: on and off within the same second for the
/// built-in microphone and the FaceTime camera); every change, of a device, the device lists
/// or the audio process list, triggers a fresh read, and a second read a moment later in case
/// the flags settle after the notification. A slow re-read every 30 s is the backstop.
@MainActor
final class CallWatcher {
  /// Called with the held state whenever it changes (on, off, or the 30 s hold starting).
  private let onChange: @MainActor (CallHold) -> Void
  private var hold = CallHold()
  private var holdTimer: Timer?
  private var backstop: Timer?
  private var settleTask: Task<Void, Never>?
  /// Objects with a listener (device ids, process ids), so one is never added twice.
  private var audioWatched: Set<AudioObjectID> = []
  private var cameraWatched: Set<CMIOObjectID> = []
  private var running = false
  /// The system-level listeners (device lists, audio process list) are added once, on the
  /// first start: a stop and start again must not add them a second time.
  private var systemListening = false
  /// What macOS said at the last read (before the hold), for the debug state.
  private(set) var raw = (microphone: false, camera: false)

  init(onChange: @escaping @MainActor (CallHold) -> Void) {
    self.onChange = onChange
  }

  var microphone: Bool { hold.microphone }
  var camera: Bool { hold.camera }

  func start() {
    guard !running else { return }
    running = true
    if !systemListening {
      systemListening = true
      addSystemListeners()
    }
    let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.read() }
    }
    t.tolerance = 5
    RunLoop.main.add(t, forMode: .common)
    backstop = t
    changed()
  }

  private func addSystemListeners() {
    var devices = Self.address(kAudioHardwarePropertyDevices)
    AudioObjectAddPropertyListenerBlock(Self.system, &devices, .main) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.changed() }
    }
    var processes = Self.address(kAudioHardwarePropertyProcessObjectList)
    AudioObjectAddPropertyListenerBlock(Self.system, &processes, .main) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.changed() }
    }
    var cameras = Self.cmioAddress(kCMIOHardwarePropertyDevices)
    CMIOObjectAddPropertyListenerBlock(
      CMIOObjectID(kCMIOObjectSystemObject), &cameras, .main
    ) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.changed() }
    }
  }

  /// Stops reporting; the held values go false at once. The listeners stay, each added once
  /// (`systemListening`, `audioWatched`, `cameraWatched`): their blocks hold `self` weakly and
  /// return early while stopped, so a later start reuses them.
  func stop() {
    guard running else { return }
    running = false
    backstop?.invalidate()
    backstop = nil
    holdTimer?.invalidate()
    holdTimer = nil
    settleTask?.cancel()
    settleTask = nil
    hold = CallHold()
    raw = (false, false)
    onChange(hold)
  }

  // MARK: Reading

  /// Something changed: watch new objects, read now and once more shortly after.
  private func changed() {
    guard running else { return }
    watchNewObjects()
    read()
    settleTask?.cancel()
    settleTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(1))
      guard !Task.isCancelled else { return }
      self?.read()
    }
  }

  private func read(at now: Date = Date()) {
    guard running else { return }
    raw = (Self.microphoneInUse(), Self.cameraInUse())
    let before = hold
    let wake = hold.update(microphone: raw.microphone, camera: raw.camera, at: now)
    holdTimer?.invalidate()
    holdTimer = nil
    if let wake {
      let t = Timer(fire: wake, interval: 0, repeats: false) { [weak self] _ in
        MainActor.assumeIsolated { self?.read() }
      }
      RunLoop.main.add(t, forMode: .common)
      holdTimer = t
    }
    if before != hold { onChange(hold) }
  }

  private func watchNewObjects() {
    for device in Self.objects(Self.system, kAudioHardwarePropertyDevices)
    where Self.hasInput(device) && !audioWatched.contains(device) {
      audioWatched.insert(device)
      var a = Self.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
      AudioObjectAddPropertyListenerBlock(device, &a, .main) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.changed() }
      }
    }
    for process in Self.objects(Self.system, kAudioHardwarePropertyProcessObjectList)
    where !audioWatched.contains(process) {
      audioWatched.insert(process)
      var a = Self.address(kAudioProcessPropertyIsRunningInput)
      AudioObjectAddPropertyListenerBlock(process, &a, .main) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.changed() }
      }
    }
    for camera in Self.cameras() where !cameraWatched.contains(camera) {
      cameraWatched.insert(camera)
      var a = Self.cameraRunningAddress
      CMIOObjectAddPropertyListenerBlock(camera, &a, .main) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.changed() }
      }
    }
  }

  // MARK: CoreAudio

  private static let system = AudioObjectID(kAudioObjectSystemObject)

  private static func address(
    _ selector: AudioObjectPropertySelector,
    _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
  ) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
      mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
  }

  private static func objects(
    _ object: AudioObjectID, _ selector: AudioObjectPropertySelector
  ) -> [AudioObjectID] {
    var a = address(selector)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(object, &a, 0, nil, &size) == noErr, size > 0 else {
      return []
    }
    var out = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(object, &a, 0, nil, &size, &out) == noErr else { return [] }
    return out
  }

  private static func uint32(
    _ object: AudioObjectID, _ selector: AudioObjectPropertySelector
  ) -> UInt32? {
    var a = address(selector)
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(object, &a, 0, nil, &size, &value) == noErr ? value : nil
  }

  private static func hasInput(_ device: AudioObjectID) -> Bool {
    var a = address(kAudioDevicePropertyStreams, kAudioDevicePropertyScopeInput)
    var size: UInt32 = 0
    return AudioObjectGetPropertyDataSize(device, &a, 0, nil, &size) == noErr && size > 0
  }

  /// Any other app's audio process reads input now, dictation apps left out.
  static func microphoneInUse() -> Bool {
    let own = ProcessInfo.processInfo.processIdentifier
    return objects(system, kAudioHardwarePropertyProcessObjectList).contains { process in
      guard uint32(process, kAudioProcessPropertyIsRunningInput) == 1 else { return false }
      var a = address(kAudioProcessPropertyPID)
      var pid: pid_t = 0
      var size = UInt32(MemoryLayout<pid_t>.size)
      guard AudioObjectGetPropertyData(process, &a, 0, nil, &size, &pid) == noErr else {
        return true
      }
      guard pid != own else { return false }
      return !DictationApps.isDictation(bundleID: bundleID(process), program: programPath(pid))
    }
  }

  /// The bundle ID macOS gives an audio process (also a command-line tool's), nil if none.
  private static func bundleID(_ process: AudioObjectID) -> String? {
    var a = address(kAudioProcessPropertyBundleID)
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(process, &a, 0, nil, &size, &value) == noErr else {
      return nil
    }
    return value?.takeRetainedValue() as String?
  }

  /// The program file of `pid`, nil when it cannot be read (the process has ended).
  private static func programPath(_ pid: pid_t) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
    guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
    return String(cString: buffer)
  }

  // MARK: CoreMediaIO

  private static func cmioAddress(
    _ selector: some BinaryInteger,
    scope: some BinaryInteger = kCMIOObjectPropertyScopeGlobal,
    element: some BinaryInteger = kCMIOObjectPropertyElementMain
  ) -> CMIOObjectPropertyAddress {
    CMIOObjectPropertyAddress(
      mSelector: CMIOObjectPropertySelector(selector), mScope: CMIOObjectPropertyScope(scope),
      mElement: CMIOObjectPropertyElement(element))
  }

  private static let cameraRunningAddress = cmioAddress(
    kCMIODevicePropertyDeviceIsRunningSomewhere, scope: kCMIOObjectPropertyScopeWildcard,
    element: kCMIOObjectPropertyElementWildcard)

  private static func cameras() -> [CMIOObjectID] {
    let system = CMIOObjectID(kCMIOObjectSystemObject)
    var a = cmioAddress(kCMIOHardwarePropertyDevices)
    var size: UInt32 = 0
    guard CMIOObjectGetPropertyDataSize(system, &a, 0, nil, &size) == 0, size > 0 else {
      return []
    }
    var out = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
    var used: UInt32 = 0
    guard CMIOObjectGetPropertyData(system, &a, 0, nil, size, &used, &out) == 0 else { return [] }
    return out
  }

  /// Any camera runs now.
  static func cameraInUse() -> Bool {
    cameras().contains { camera in
      var a = cameraRunningAddress
      var value: UInt32 = 0
      var used: UInt32 = 0
      return CMIOObjectGetPropertyData(
        camera, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &value) == 0 && value != 0
    }
  }
}
