import Foundation

// VPN state in the notch: pure logic. The app feeds it two sources and draws what it says.
// - The interface watcher (app: VPNWatcher): macOS network-interface change events, each one
//   re-read with getifaddrs, reduced here to one `VPNTunnel?` (`VPNInterfaceRule`). It is the
//   truth for up / down and works for any VPN app. No polling, no network traffic.
// - The sender script (hooks/claude-notch-vpn.sh, POST /vpn): `VPNReport`. It adds the moments
//   the interfaces cannot show (connecting, failed with a reason) and the VPN's name.
// `VPNTracker` merges both with injected dates; `VPNEar`, `VPNMoment` and `VPNFooter` say what
// the ear, the wing and the panel show.

// MARK: - Settings

/// Settings > Modules > VPN and Quick settings > VPN. Stored as a Bool under `defaultsKey` (app
/// domain); a fresh install (nothing saved) is on.
public enum VPNModule {
  /// UserDefaults key (app domain), a Bool.
  public static let defaultsKey = "module.vpn"
  /// What an install without a saved choice uses: on.
  public static let fallback = true

  /// The stored Bool, or the fallback when nothing (or something that is not a Bool) is stored.
  public static func enabled(stored: Any?) -> Bool {
    stored as? Bool ?? fallback
  }
}

// MARK: - Text from outside

/// Cleans a name or reason that came from outside the app (the sender script, a network
/// service's name) so it is one printable line of bounded size.
public enum VPNText {
  /// Combining marks (Unicode Mn, Me) kept in a row; more stack into a tower of accents
  /// ("Zalgo" text) that draws far above and below the line. Three cover real text (a
  /// Vietnamese letter, an emoji keycap).
  public static let maxMarksInARow = 3
  /// A limit in characters (grapheme clusters) also allows at most this many Unicode scalars
  /// per character: one character can otherwise hold any number of them (a run of Hangul
  /// leading consonants is one character).
  public static let maxScalarsPerCharacter = 4

  /// Blank letters and symbols that draw nothing (Hangul fillers, the braille blank, Khmer
  /// inherent vowels, the Mongolian vowel separator). They are not whitespace or format
  /// characters, so without this a name made of them would look like a blank, valid name.
  static let blanks: Set<UInt32> = [0x115F, 0x1160, 0x17B4, 0x17B5, 0x180E, 0x2800, 0x3164, 0xFFA0]

  /// Control characters (Unicode Cc) that are whitespace (tab, newline, CR, VT, FF, NEL), the
  /// line / paragraph separators (Zl, Zp) and the blanks (`blanks`) become a space; every other
  /// control (Cc) and format character (Cf: bidi overrides, zero-width marks) is removed, and so
  /// is a combining mark past `maxMarksInARow` in a row. Runs of whitespace collapse to one
  /// space, and the ends are trimmed. Empty after that: nil.
  public static func clean(_ s: String) -> String? {
    var spaced = ""
    var marks = 0
    for scalar in s.unicodeScalars {
      let category = scalar.properties.generalCategory
      if category == .nonspacingMark || category == .enclosingMark {
        marks += 1
        if marks <= maxMarksInARow { spaced.unicodeScalars.append(scalar) }
        continue
      }
      marks = 0
      if blanks.contains(scalar.value) {
        spaced.unicodeScalars.append(" ")
        continue
      }
      switch category {
      case .control:
        // Tab through CR, and NEL, are whitespace; every other control is dropped.
        if (0x09...0x0D).contains(scalar.value) || scalar.value == 0x85 {
          spaced.unicodeScalars.append(" ")
        }
      case .lineSeparator, .paragraphSeparator:
        spaced.unicodeScalars.append(" ")
      case .format:
        continue
      default:
        spaced.unicodeScalars.append(scalar)
      }
    }
    let collapsed = spaced.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    return collapsed.isEmpty ? nil : collapsed
  }

  /// `s` is at most `limit` characters and `limit * maxScalarsPerCharacter` scalars long.
  public static func fits(_ s: String, limit: Int) -> Bool {
    s.count <= limit && s.unicodeScalars.count <= limit * maxScalarsPerCharacter
  }

  /// The longest start of `s` that `fits` `limit`, cut between characters.
  public static func prefix(_ s: String, limit: Int) -> String {
    var out = ""
    var scalars = 0
    for character in s.prefix(limit) {
      scalars += character.unicodeScalars.count
      if scalars > limit * maxScalarsPerCharacter { break }
      out.append(character)
    }
    return out
  }
}

// MARK: - Interfaces

/// One network interface as getifaddrs reports it, its addresses grouped (the app reads them).
public struct VPNInterface: Sendable, Equatable {
  /// BSD name: "utun4", "en0".
  public var name: String
  /// IFF_UP.
  public var isUp: Bool
  /// IFF_RUNNING.
  public var isRunning: Bool
  /// Numeric IPv4 addresses ("10.8.0.6").
  public var ipv4: [String]
  /// Numeric IPv6 addresses, possibly with a scope ("fe80::1%utun3").
  public var ipv6: [String]

  public init(name: String, isUp: Bool, isRunning: Bool, ipv4: [String] = [], ipv6: [String] = []) {
    self.name = name
    self.isUp = isUp
    self.isRunning = isRunning
    self.ipv4 = ipv4
    self.ipv6 = ipv6
  }
}

/// The VPN tunnel the watcher sees now.
public struct VPNTunnel: Sendable, Equatable {
  /// BSD name of the interface ("utun4").
  public var interface: String
  /// Its first IPv4 address, else its first non-link-local IPv6 address.
  public var address: String?
  /// The user-defined name of the macOS network service on this interface, when
  /// SystemConfiguration has one (`VPNServiceNames`).
  public var serviceName: String?

  public init(interface: String, address: String?, serviceName: String? = nil) {
    self.interface = interface
    self.address = address
    self.serviceName = serviceName
  }
}

/// Which interfaces are a connected VPN.
public enum VPNInterfaceRule {
  /// Name prefixes of tunnel interfaces.
  public static let prefixes = ["utun", "ipsec", "ppp", "tun", "tap"]

  /// The name starts with one of `prefixes` ("utun4", "ppp0"; never "en0").
  public static func hasTunnelName(_ name: String) -> Bool {
    prefixes.contains { name.hasPrefix($0) }
  }

  /// fe80::/10, with or without a "%scope" suffix, any letter case.
  public static func isLinkLocalIPv6(_ address: String) -> Bool {
    var text = Substring(address)
    if let percent = text.firstIndex(of: "%") {
      text = text[..<percent]
    }
    let head = text.prefix(while: { $0 != ":" })
    guard !head.isEmpty, let value = UInt16(head, radix: 16) else { return false }
    return value & 0xFFC0 == 0xFE80
  }

  /// A connected VPN: a tunnel name, IFF_UP and IFF_RUNNING, and an IPv4 address or a
  /// non-link-local IPv6 address. macOS's own utun interfaces carry only fe80:: addresses; a
  /// stale utun can keep an IPv4 address without IFF_UP. Neither counts.
  public static func isTunnel(_ interface: VPNInterface) -> Bool {
    hasTunnelName(interface.name) && interface.isUp && interface.isRunning
      && (!interface.ipv4.isEmpty || interface.ipv6.contains { !isLinkLocalIPv6($0) })
  }

  /// The tunnel to show, nil when none is up. With several: one with an IPv4 address first,
  /// then the lowest name in numeric order ("utun2" before "utun10"). `serviceNames` maps an
  /// interface name to its network service's name (`VPNServiceNames.byInterface`).
  public static func tunnel(in interfaces: [VPNInterface], serviceNames: [String: String] = [:])
    -> VPNTunnel?
  {
    let candidates = interfaces.filter { isTunnel($0) }.sorted { a, b in
      let aHasIPv4 = !a.ipv4.isEmpty
      let bHasIPv4 = !b.ipv4.isEmpty
      if aHasIPv4 != bHasIPv4 { return aHasIPv4 }
      return a.name.compare(b.name, options: .numeric) == .orderedAscending
    }
    guard let chosen = candidates.first else { return nil }
    let address = chosen.ipv4.first ?? chosen.ipv6.first(where: { !isLinkLocalIPv6($0) })
    return VPNTunnel(
      interface: chosen.name, address: address, serviceName: serviceNames[chosen.name])
  }
}

/// The user-defined names of macOS network services by interface, from SystemConfiguration's
/// dynamic store: `State:/Network/Service/<id>/IPv4` (or IPv6) carries `InterfaceName`, and
/// `Setup:/Network/Service/<id>` carries `UserDefinedName`. VPN apps that register a service
/// (Tailscale, WireGuard, Cisco, the built-in IKEv2 / L2TP) appear there.
public enum VPNServiceNames {
  /// interface name -> cleaned service name (`VPNText.clean`, cut to `VPNReport.maxName`
  /// characters by `VPNText.prefix`). A service without a usable name is skipped; two services on one interface:
  /// the one with the smaller service id wins.
  public static func byInterface(
    interfaceByService: [String: String], nameByService: [String: String]
  ) -> [String: String] {
    var map: [String: String] = [:]
    for service in interfaceByService.keys.sorted() {
      guard let interface = interfaceByService[service],
        let raw = nameByService[service], let cleaned = VPNText.clean(raw)
      else { continue }
      if map[interface] == nil {
        map[interface] = VPNText.prefix(cleaned, limit: VPNReport.maxName)
      }
    }
    return map
  }
}

// MARK: - Sender reports (POST /vpn)

/// One report from the sender script: `{"state": "connecting" | "connected" | "failed" |
/// "disconnected", "name"?: string, "reason"?: string}`. These strings are only ever drawn as
/// text; they never reach a shell or AppleScript.
public struct VPNReport: Sendable, Equatable {
  public enum State: String, Sendable, CaseIterable {
    case connecting
    case connected
    case failed
    case disconnected
  }

  public static let maxName = 40
  public static let maxReason = 80
  /// A larger body is rejected before it is parsed.
  public static let maxBody = 2048

  public var state: State
  public var name: String?
  public var reason: String?

  public init(state: State, name: String? = nil, reason: String? = nil) {
    self.state = state
    self.name = name
    self.reason = reason
  }

  /// The report in `body`, or nil when it is not a valid one: an empty or oversized body, not
  /// a JSON object, `state` missing or not one of the four (exact, lowercase), `name` or
  /// `reason` present but neither a string nor null, or longer than `maxName` / `maxReason`
  /// characters (`VPNText.fits`) after `VPNText.clean`. Unknown keys are ignored; a name or reason that cleans
  /// to nothing counts as absent.
  public static func parse(_ body: Data) -> VPNReport? {
    guard !body.isEmpty, body.count <= maxBody else { return nil }
    guard let object = try? JSONSerialization.jsonObject(with: body),
      let dict = object as? [String: Any]
    else { return nil }
    guard let stateText = dict["state"] as? String, let state = State(rawValue: stateText)
    else { return nil }

    var texts: [String?] = []
    for (key, limit) in [("name", maxName), ("reason", maxReason)] {
      guard let raw = dict[key], !(raw is NSNull) else {
        texts.append(nil)
        continue
      }
      guard let text = raw as? String else { return nil }
      guard let cleaned = VPNText.clean(text) else {
        texts.append(nil)
        continue
      }
      guard VPNText.fits(cleaned, limit: limit) else { return nil }
      texts.append(cleaned)
    }
    return VPNReport(state: state, name: texts[0], reason: texts[1])
  }
}

// MARK: - State

public enum VPNPhase: Sendable, Equatable {
  case off
  /// The sender said a connect is running. `since`: its first report (the panel counts from
  /// it); `heard`: its latest report (the loop's rest and the give-up count from it).
  case connecting(since: Date, heard: Date)
  /// `since`: when the tunnel came up (the watcher), or the sender's report.
  case connected(since: Date)
  /// Was up, now down. `at`: when it went down (the panel's "dropped at"); `noticed`: when the
  /// drop was known, after the flap window for one the interfaces saw (the ear's hold and the
  /// panel's `VPNTracker.droppedLinger` count from it). Then `.off`.
  case dropped(at: Date, noticed: Date)
  /// The sender said the connect failed. Stays until the next VPN event (with a tunnel up, the
  /// ear shows the steady lock again once the failure is seen).
  case failed(at: Date, reason: String?)
}

/// What the app shows: the phase and which VPN it is.
public struct VPNStatus: Sendable, Equatable {
  public var phase: VPNPhase
  /// Name priority: the sender's name, else the network service's name, else the interface.
  public var name: String?
  /// The tunnel's address (`VPNTunnel.address`), nil without a tunnel.
  public var address: String?
  /// The tunnel's interface, nil without a tunnel.
  public var interface: String?
  /// The user opened the panel since the failure (`VPNTracker.markSeen`).
  public var failedSeen: Bool

  public init(
    phase: VPNPhase = .off, name: String? = nil, address: String? = nil,
    interface: String? = nil, failedSeen: Bool = false
  ) {
    self.phase = phase
    self.name = name
    self.address = address
    self.interface = interface
    self.failedSeen = failedSeen
  }
}

/// A moment the ear (and for `failed` the wing) animates once. Only in Normal.
public enum VPNMoment: Sendable, Equatable {
  /// Loop while a reconnect runs.
  case connecting
  /// One-shot click.
  case connected
  /// One-shot seal break.
  case dropped
  /// One-shot shake, then the wing note with the reason.
  case failed(reason: String?)

  /// Moments follow the module-note rule: they play in Normal only.
  public func plays(in mode: AlertMode) -> Bool {
    mode.showsModuleNotes
  }

  /// The wing note of a failure ("VPN didn't connect" / the reason, or "no reason given"),
  /// source `.vpn`, id "vpn:failed:<whole seconds of t>", valid for 60 s. nil for the other
  /// moments (the ear alone says them).
  public func note(at t: Date) -> ModuleNote? {
    guard case .failed(let reason) = self else { return nil }
    return ModuleNote(
      source: .vpn,
      id: "vpn:failed:\(Int(t.timeIntervalSince1970))",
      title: loc("VPN didn't connect"),
      subtitle: reason ?? loc("no reason given"),
      validUntil: t + 60)
  }
}

/// Merges the watcher's tunnel and the sender's reports into one `VPNStatus`, and says which
/// moment to play. Every call takes the time; nothing here reads the clock or polls: the app
/// sleeps until `nextWake(after:)` and calls `advance(to:)`.
///
/// Each mutating call first commits what is due at `t` (as `advance(to:)` does) and returns the
/// newest moment: its own if it has one, else the committed one. Whenever the phase says no VPN
/// (`.off`) while the interfaces see a tunnel and nothing waits, the phase follows the
/// interfaces back to `.connected`, with no moment.
public struct VPNTracker: Sendable {
  /// A tunnel counts as connected once it has been up with an address this long.
  public static let connectDebounce: TimeInterval = 0.4
  /// Down and up again within this long is no change: no drop, no click.
  public static let flapWindow: TimeInterval = 2
  /// The dropped ear holds this long after the drop is noticed, then leaves.
  public static let droppedEarHold: TimeInterval = 3
  /// The panel shows "VPN dropped at …" this long after the drop is noticed, then the phase
  /// is `.off`.
  public static let droppedLinger: TimeInterval = 600
  /// The connecting loop stops (rests, static) after this long without a further report.
  public static let connectingLoopLimit: TimeInterval = 60
  /// A connect with no further report this long is over (cancelled, or its script died): the
  /// phase follows the interfaces again (`.connected` with a tunnel up, else `.off`).
  public static let connectingGiveUp: TimeInterval = 180

  private var baselineSeen = false
  /// The watcher's last verdict.
  private var watcher: VPNTunnel?
  private var phase: VPNPhase = .off
  /// The tunnel appeared; waiting for `connectDebounce`.
  private var pendingUpSince: Date?
  /// The tunnel is gone while connected; waiting for `flapWindow`.
  private var pendingDownSince: Date?
  private var senderName: String?
  private var failedSeen = false
  /// The running connect started from `.connected` (a reconnect): its `disconnected` is a drop.
  /// One that started without a VPN up just ends.
  private var connectingFromUp = false

  public init() {}

  /// The current status.
  public var status: VPNStatus {
    VPNStatus(
      phase: phase,
      name: senderName ?? watcher?.serviceName ?? watcher?.interface,
      address: watcher?.address,
      interface: watcher?.interface,
      failedSeen: failedSeen)
  }

  /// The watcher's verdict after an interface event (or at start). The first call is the
  /// baseline: a tunnel already up is `.connected(since: t)` with no moment (the ear just
  /// appears at launch).
  public mutating func observe(_ tunnel: VPNTunnel?, at t: Date) -> VPNMoment? {
    let due = commit(t)
    if !baselineSeen {
      baselineSeen = true
      watcher = tunnel
      if tunnel != nil, phase == .off {
        phase = .connected(since: t)
      }
      return due
    }
    let previous = watcher
    let wasUp = previous != nil
    let isUp = tunnel != nil
    watcher = tunnel
    if wasUp == isUp {
      // A connect reported while a tunnel was already up: another tunnel, or a new address on
      // the same one, is that connect arriving.
      if let previous, let tunnel, isConnecting, pendingUpSince == nil,
        previous.interface != tunnel.interface || previous.address != tunnel.address
      {
        pendingUpSince = t
      }
      return due
    }
    if isUp {
      if pendingDownSince != nil {
        pendingDownSince = nil
      } else if !isConnected {
        pendingUpSince = t
      }
    } else {
      if pendingUpSince != nil {
        pendingUpSince = nil
      } else if isConnected {
        pendingDownSince = t
      }
    }
    return due
  }

  /// A sender report, already validated.
  public mutating func receive(_ report: VPNReport, at t: Date) -> VPNMoment? {
    let due = commit(t)
    if let name = report.name {
      senderName = name
    }
    var own: VPNMoment?
    switch report.state {
    case .connecting:
      pendingDownSince = nil
      if case .connecting(let since, _) = phase {
        // The same connect, still running: no new moment, but it counts as news.
        phase = .connecting(since: since, heard: t)
      } else {
        connectingFromUp = isConnected
        phase = .connecting(since: t, heard: t)
        own = .connecting
      }
    case .connected:
      pendingUpSince = nil
      pendingDownSince = nil
      if !isConnected {
        phase = .connected(since: t)
        own = .connected
      }
    case .failed:
      pendingUpSince = nil
      pendingDownSince = nil
      phase = .failed(at: t, reason: report.reason)
      failedSeen = false
      own = .failed(reason: report.reason)
    case .disconnected:
      pendingUpSince = nil
      pendingDownSince = nil
      switch phase {
      case .connected:
        phase = .dropped(at: t, noticed: t)
        own = .dropped
      case .connecting where connectingFromUp:
        phase = .dropped(at: t, noticed: t)
        own = .dropped
      case .dropped:
        break
      case .connecting, .failed, .off:
        // A connect that never got up ends without a "dropped" moment.
        phase = .off
        senderName = nil
      }
      followTheInterfaces(t)
    }
    return own ?? due
  }

  /// Commits what is due at `t`: a pending connect (`connectDebounce`), a pending drop
  /// (`flapWindow`), the end of a forgotten connect (`connectingGiveUp`), the end of the
  /// dropped linger.
  public mutating func advance(to t: Date) -> VPNMoment? {
    commit(t)
  }

  /// The panel was opened: a failure is seen (the red ear goes).
  public mutating func markSeen() {
    if case .failed = phase {
      failedSeen = true
    }
  }

  /// The next moment after `t` when something changes by time alone (a debounce or flap
  /// window ends, the dropped ear leaves, the dropped linger ends, the connecting loop stops,
  /// a forgotten connect is given up), or nil when nothing waits.
  public func nextWake(after t: Date) -> Date? {
    var candidates: [Date] = []
    if let since = pendingUpSince {
      candidates.append(since + Self.connectDebounce)
    }
    if let since = pendingDownSince {
      candidates.append(since + Self.flapWindow)
    }
    switch phase {
    case .connecting(_, let heard):
      candidates.append(heard + Self.connectingLoopLimit)
      candidates.append(heard + Self.connectingGiveUp)
    case .dropped(_, let noticed):
      candidates.append(noticed + Self.droppedEarHold)
      candidates.append(noticed + Self.droppedLinger)
    case .off, .connected, .failed:
      break
    }
    return candidates.filter { $0 > t }.min()
  }

  private var isConnected: Bool {
    if case .connected = phase { return true }
    return false
  }

  private var isConnecting: Bool {
    if case .connecting = phase { return true }
    return false
  }

  /// Applies the time-based transitions due at `t` and returns the moment they produce, if any.
  private mutating func commit(_ t: Date) -> VPNMoment? {
    var moment: VPNMoment?
    if let since = pendingUpSince, t >= since + Self.connectDebounce {
      pendingUpSince = nil
      // A tunnel no running connect announced: a name a script sent earlier was another VPN's.
      if !isConnecting { senderName = nil }
      phase = .connected(since: since)
      moment = .connected
    } else if let since = pendingDownSince, t >= since + Self.flapWindow {
      pendingDownSince = nil
      phase = .dropped(at: since, noticed: t)
      moment = .dropped
    }
    if case .connecting(_, let heard) = phase, t >= heard + Self.connectingGiveUp {
      phase = .off
      senderName = nil
    }
    if case .dropped(_, let noticed) = phase, t >= noticed + Self.droppedLinger {
      phase = .off
      senderName = nil
    }
    followTheInterfaces(t)
    return moment
  }

  /// No VPN by the phase, but a tunnel by the interfaces with nothing waiting (another VPN
  /// stayed up, or a report raced the debounce): the steady lock comes back, with no moment.
  private mutating func followTheInterfaces(_ t: Date) {
    guard phase == .off, watcher != nil, pendingUpSince == nil, pendingDownSince == nil
    else { return }
    phase = .connected(since: t)
  }
}

// MARK: - What the notch shows

/// The look of the lock ear right of the notch.
public enum VPNEarLook: Sendable, Equatable {
  /// Closed jade lock: the VPN is steadily up.
  case locked
  /// Open hollow lock; `looping` until `VPNTracker.connectingLoopLimit` has passed.
  case connecting(looping: Bool)
  /// Open hollow lock, slumped, for `VPNTracker.droppedEarHold`.
  case dropped
  /// Red lock with "!": a failure not seen yet.
  case alert
}

public enum VPNEar {
  /// What the ear shows (nil: no ear). The steady lock shows in every mode, as Spotify's ears
  /// do; the moments' looks (connecting, dropped, alert) only in Normal. While a connect runs or
  /// after a failure, a tunnel the interfaces still see keeps the steady lock wherever the
  /// moment's look does not show (Quiet, Meeting, a failure already seen).
  public static func look(_ status: VPNStatus, mode: AlertMode, at now: Date) -> VPNEarLook? {
    let tunnelUp = status.interface != nil
    switch status.phase {
    case .connected:
      return .locked
    case .off:
      return nil
    case .connecting(_, let heard):
      guard mode == .normal else { return tunnelUp ? .locked : nil }
      return .connecting(looping: now < heard + VPNTracker.connectingLoopLimit)
    case .dropped(_, let noticed):
      guard mode == .normal else { return nil }
      return now < noticed + VPNTracker.droppedEarHold ? .dropped : nil
    case .failed:
      if mode == .normal, !status.failedSeen { return .alert }
      return tunnelUp ? .locked : nil
    }
  }
}

/// The one line under the open panel (above the clasp). The label is just "VPN"; which VPN
/// (name, address) shows only once the user clicks the clasp or the line (`revealed`).
public struct VPNFooter: Sendable, Equatable {
  public enum Tone: Sendable, Equatable {
    /// Jade lead; the panel's rim and glow show.
    case connected
    /// Secondary white.
    case connecting
    /// Error colour lead.
    case failed
    /// Tertiary.
    case dropped
  }

  public var tone: Tone
  /// "VPN connected", drawn semibold in the tone's colour.
  public var lead: String
  /// The parts after it, each drawn after " · ".
  public var details: [String]

  public init(tone: Tone, lead: String, details: [String]) {
    self.tone = tone
    self.lead = lead
    self.details = details
  }

  /// The whole line: the lead and the details joined by " · ".
  public var line: String {
    ([lead] + details).joined(separator: " · ")
  }

  /// The footer for `status` at `now`, nil when the panel shows none (off, or a drop noticed
  /// longer than `VPNTracker.droppedLinger` ago). Times are 24 h "HH:mm" in `timeZone`.
  /// - connected: "VPN connected · since 09:41", revealed adds name and address.
  /// - connecting: "VPN connecting… · 0:12" (time since), revealed adds the name.
  /// - failed: "VPN didn't connect · <reason> · 09:41", revealed adds the name.
  /// - dropped: "VPN dropped at 09:41", revealed adds the name.
  /// A missing name or address is left out.
  public static func make(
    _ status: VPNStatus, revealed: Bool, at now: Date, timeZone: TimeZone = .current
  ) -> VPNFooter? {
    let revealedParts: [String?] = revealed ? [status.name, status.address] : []
    switch status.phase {
    case .off:
      return nil
    case .connected(let since):
      let hhmm = clock(since, timeZone: timeZone)
      return VPNFooter(
        tone: .connected, lead: loc("VPN connected"),
        details: compact([loc("since \(hhmm)")] + revealedParts))
    case .connecting(let since, _):
      return VPNFooter(
        tone: .connecting, lead: loc("VPN connecting…"),
        details: compact([NowPlaying.clock(now.timeIntervalSince(since))]
          + (revealed ? [status.name] : [])))
    case .failed(let at, let reason):
      let hhmm = clock(at, timeZone: timeZone)
      return VPNFooter(
        tone: .failed, lead: loc("VPN didn't connect"),
        details: compact([reason, hhmm] + (revealed ? [status.name] : [])))
    case .dropped(let at, let noticed):
      if now >= noticed + VPNTracker.droppedLinger { return nil }
      let hhmm = clock(at, timeZone: timeZone)
      return VPNFooter(
        tone: .dropped, lead: loc("VPN dropped at \(hhmm)"),
        details: compact(revealed ? [status.name] : []))
    }
  }

  /// "09:41": 24 h, two-digit hours and minutes, in `timeZone`.
  public static func clock(_ date: Date, timeZone: TimeZone) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let parts = calendar.dateComponents([.hour, .minute], from: date)
    return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
  }

  /// The non-nil parts, in order.
  private static func compact(_ parts: [String?]) -> [String] {
    parts.compactMap { $0 }
  }
}
