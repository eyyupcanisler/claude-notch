import ClaudeNotchCore
import Darwin
import Foundation
import OSLog
import SystemConfiguration

private let vpnLog = Logger(subsystem: "com.eyyupcan.claudenotch", category: "vpn")

/// Something that reports the VPN tunnel macOS has up (`VPNWatcher`; a fake in tests).
@MainActor
protocol VPNTunnelSource: AnyObject {
  /// Starts watching; `onChange` gets the current verdict at once (the baseline) and again
  /// after every interface change. false: watching could not start (nothing is kept, and
  /// `onChange` is never called); the caller may try again later.
  @discardableResult
  func start(onChange: @escaping @MainActor (VPNTunnel?) -> Void) -> Bool
  func stop()
}

/// Watches macOS's network interfaces for a VPN tunnel, for any VPN app. Event-driven only:
/// SystemConfiguration's dynamic store tells it when an interface's IPv4 / IPv6 state or the
/// global IPv4 state changes, and each time it re-reads every interface with getifaddrs
/// (`VPNInterfaceRule` decides). No timer, no network traffic.
@MainActor
final class VPNWatcher: VPNTunnelSource {
  /// The store keys whose changes mean "look again".
  static let patterns = [
    "State:/Network/Interface/.*/IPv4",
    "State:/Network/Interface/.*/IPv6",
    "State:/Network/Global/IPv4",
  ]

  /// What the C callback reaches through the store's context. Retained while the store lives
  /// (released in `stop`); it holds the watcher weakly.
  private final class Box {
    weak var watcher: VPNWatcher?
    init(_ watcher: VPNWatcher) { self.watcher = watcher }
  }

  private var store: SCDynamicStore?
  private var source: CFRunLoopSource?
  private var box: Unmanaged<Box>?
  private var onChange: (@MainActor (VPNTunnel?) -> Void)?

  var running: Bool { store != nil }

  @discardableResult
  func start(onChange: @escaping @MainActor (VPNTunnel?) -> Void) -> Bool {
    guard store == nil else { return true }
    let box = Unmanaged.passRetained(Box(self))
    var context = SCDynamicStoreContext(
      version: 0, info: box.toOpaque(), retain: nil, release: nil, copyDescription: nil)
    guard
      let store = SCDynamicStoreCreate(
        nil, "ClaudeNotch VPN" as CFString,
        { _, _, info in
          guard let info else { return }
          let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
          // The source is on the main run loop.
          MainActor.assumeIsolated { box.watcher?.read() }
        }, &context)
    else {
      box.release()
      vpnLog.error("could not create the dynamic store")
      return false
    }
    guard SCDynamicStoreSetNotificationKeys(store, nil, Self.patterns as CFArray),
      let source = SCDynamicStoreCreateRunLoopSource(nil, store, 0)
    else {
      box.release()
      vpnLog.error("could not watch the dynamic store")
      return false
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    self.onChange = onChange
    self.store = store
    self.source = source
    self.box = box
    read()
    return true
  }

  /// Stops the callbacks and drops the store; nothing stays allocated.
  func stop() {
    if let source {
      CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
      CFRunLoopSourceInvalidate(source)
    }
    if let store { SCDynamicStoreSetNotificationKeys(store, nil, nil) }
    source = nil
    store = nil
    onChange = nil
    // Safe now: the invalidated source calls back no more.
    box?.release()
    box = nil
  }

  /// One look: every interface, the tunnel among them (with its service's name), to `onChange`.
  private func read() {
    guard let onChange else { return }
    let interfaces = Self.interfaces()
    let names =
      interfaces.contains(where: VPNInterfaceRule.isTunnel)
      ? store.map(Self.serviceNames(in:)) ?? [:] : [:]
    onChange(VPNInterfaceRule.tunnel(in: interfaces, serviceNames: names))
  }

  /// getifaddrs, grouped by interface name, numeric IPv4 and IPv6 addresses.
  static func interfaces() -> [VPNInterface] {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let first = head else { return [] }
    defer { freeifaddrs(head) }
    var order: [String] = []
    var byName: [String: VPNInterface] = [:]
    for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
      let ifa = entry.pointee
      guard let cName = ifa.ifa_name else { continue }
      let name = String(cString: cName)
      if byName[name] == nil {
        order.append(name)
        byName[name] = VPNInterface(
          name: name, isUp: ifa.ifa_flags & UInt32(IFF_UP) != 0,
          isRunning: ifa.ifa_flags & UInt32(IFF_RUNNING) != 0)
      }
      guard let addr = ifa.ifa_addr else { continue }
      let family = Int32(addr.pointee.sa_family)
      guard family == AF_INET || family == AF_INET6, let text = numericHost(addr) else { continue }
      if family == AF_INET {
        byName[name]?.ipv4.append(text)
      } else {
        byName[name]?.ipv6.append(text)
      }
    }
    return order.compactMap { byName[$0] }
  }

  private static func numericHost(_ addr: UnsafeMutablePointer<sockaddr>) -> String? {
    var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
    let result = getnameinfo(
      addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
    guard result == 0 else { return nil }
    return host.withUnsafeBufferPointer { buffer in
      buffer.baseAddress.map { String(cString: $0) }
    }
  }

  /// interface -> the user-defined name of the network service on it, from the same store:
  /// `State:/Network/Service/<id>/IPv4|IPv6` carries `InterfaceName`,
  /// `Setup:/Network/Service/<id>` carries `UserDefinedName`.
  static func serviceNames(in store: SCDynamicStore) -> [String: String] {
    var interfaceByService: [String: String] = [:]
    for pattern in ["State:/Network/Service/[^/]+/IPv4", "State:/Network/Service/[^/]+/IPv6"] {
      guard let keys = SCDynamicStoreCopyKeyList(store, pattern as CFString) as? [String] else {
        continue
      }
      for key in keys {
        // "State:", "Network", "Service", "<id>", "IPv4"
        let parts = key.split(separator: "/")
        guard parts.count >= 5 else { continue }
        let id = String(parts[3])
        guard interfaceByService[id] == nil,
          let value = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
          let interface = value["InterfaceName"] as? String
        else { continue }
        interfaceByService[id] = interface
      }
    }
    var nameByService: [String: String] = [:]
    for id in interfaceByService.keys
    where VPNInterfaceRule.hasTunnelName(interfaceByService[id] ?? "") {
      if let setup = SCDynamicStoreCopyValue(store, "Setup:/Network/Service/\(id)" as CFString)
        as? [String: Any], let name = setup["UserDefinedName"] as? String
      {
        nameByService[id] = name
      }
    }
    return VPNServiceNames.byInterface(
      interfaceByService: interfaceByService, nameByService: nameByService)
  }
}
