import Foundation

// Pure logic of the non-Claude modules (calendar, timer, battery). The app adapters only feed
// them system events; nothing here polls.

// MARK: - Calendar

/// One calendar event, as much as the notch needs.
public struct CalendarItem: Sendable, Equatable {
  public var id: String
  public var title: String
  public var start: Date
  public var end: Date
  public var isAllDay: Bool
  public var location: String?
  /// Video meeting link (Google Meet / Zoom …), when the event has one.
  public var joinURL: URL?
  /// The event's own reminders, as seconds before its start (Google Calendar reminders, macOS
  /// alarms). nil: the calendar says nothing, the app's default lead applies; empty: the event
  /// has no reminders.
  public var alerts: [TimeInterval]?

  public init(
    id: String, title: String, start: Date, end: Date, isAllDay: Bool = false,
    location: String? = nil, joinURL: URL? = nil, alerts: [TimeInterval]? = nil
  ) {
    self.alerts = alerts
    self.id = id
    self.title = title
    self.start = start
    self.end = end
    self.isAllDay = isAllDay
    self.location = location
    self.joinURL = joinURL
  }
}

public enum CalendarReminder {
  /// A reminder drops this long before an event.
  public static let lead: TimeInterval = 10 * 60
  /// The panel tile shows events starting within this window.
  public static let horizon: TimeInterval = 12 * 3600

  /// The next timed event that has not ended and starts within the horizon (all-day events
  /// never count: they would fill the tile all day).
  public static func next(_ items: [CalendarItem], now: Date) -> CalendarItem? {
    items
      .filter { !$0.isAllDay && $0.end > now && $0.start.timeIntervalSince(now) <= horizon }
      .min { $0.start < $1.start }
  }

  /// The moments `item` should be announced: its own reminders when `useEventAlerts` and it
  /// has them, else `lead` before the start.
  public static func alertTimes(_ item: CalendarItem, useEventAlerts: Bool) -> [Date] {
    let offsets = useEventAlerts ? (item.alerts ?? [lead]) : [lead]
    return Set(offsets.filter { $0 >= 0 }).map { item.start.addingTimeInterval(-$0) }.sorted()
  }

  /// "event@seconds-before": one key per reminder, so a 1 h and a 10 min reminder both show.
  static func key(_ item: CalendarItem, _ at: Date) -> String {
    "\(item.id)@\(Int(item.start.timeIntervalSince(at)))"
  }

  /// Reminders due now and not shown yet: per event only its latest due one (an app that
  /// started late never replays an old one); every due key comes back in `keys` to mark shown.
  /// An event already running is never reminded.
  public static func due(
    _ items: [CalendarItem], now: Date, shown: Set<String>, useEventAlerts: Bool = true
  ) -> (items: [CalendarItem], keys: Set<String>) {
    var out: [CalendarItem] = []
    var keys: Set<String> = []
    for item in items where !item.isAllDay && item.start > now {
      let dueKeys = alertTimes(item, useEventAlerts: useEventAlerts)
        .filter { $0 <= now }.map { key(item, $0) }.filter { !shown.contains($0) }
      guard !dueKeys.isEmpty else { continue }
      keys.formUnion(dueKeys)
      out.append(item)
    }
    return (out.sorted { $0.start < $1.start }, keys)
  }

  /// The next moment a reminder becomes due (the one wake-up to schedule), nil when none.
  public static func nextWake(
    _ items: [CalendarItem], now: Date, shown: Set<String>, useEventAlerts: Bool = true
  ) -> Date? {
    items.filter { !$0.isAllDay && $0.start > now }
      .flatMap { item in
        alertTimes(item, useEventAlerts: useEventAlerts)
          .filter { !shown.contains(key(item, $0)) }
      }
      .map { max(now, $0) }
      .min()
  }

  /// "10 min" / "0 min" until the start, whole minutes rounded up.
  public static func untilText(_ item: CalendarItem, now: Date) -> (digits: String, unit: String) {
    let s = item.start.timeIntervalSince(now)
    if s <= 30 { return ("0", loc("min")) }
    let m = Int((s / 60).rounded(.up))
    if m < 60 { return ("\(m)", loc("min")) }
    return ("\(m / 60)", loc("h"))
  }
}

// MARK: - Timer

/// A focus timer: idle → running → (paused ↔ running) → finished → idle.
public struct FocusTimer: Sendable, Equatable {
  public enum State: Sendable, Equatable {
    case idle
    case running(endsAt: Date)
    case paused(remaining: TimeInterval)
    case finished(at: Date)
  }

  public private(set) var state: State = .idle
  public var duration: TimeInterval

  public init(duration: TimeInterval = 25 * 60) {
    self.duration = duration
  }

  public var isRunning: Bool {
    if case .running = state { return true }
    return false
  }

  /// One tap on the tile: start / pause / resume; a finished timer starts again.
  public mutating func toggle(at t: Date) {
    switch state {
    case .idle, .finished: state = .running(endsAt: t.addingTimeInterval(duration))
    case .running(let end): state = .paused(remaining: max(0, end.timeIntervalSince(t)))
    case .paused(let r): state = .running(endsAt: t.addingTimeInterval(r))
    }
  }

  public mutating func reset() {
    state = .idle
  }

  public func remaining(at t: Date) -> TimeInterval {
    switch state {
    case .idle: return duration
    case .running(let end): return max(0, end.timeIntervalSince(t))
    case .paused(let r): return r
    case .finished: return 0
    }
  }

  /// 0 at the start, 1 when done.
  public func progress(at t: Date) -> Double {
    guard duration > 0 else { return 1 }
    return min(1, max(0, 1 - remaining(at: t) / duration))
  }

  /// Moves a running timer whose time is up to `.finished`. Returns true on that edge only.
  @discardableResult
  public mutating func settle(at t: Date) -> Bool {
    guard case .running(let end) = state, end <= t else { return false }
    state = .finished(at: end)
    return true
  }
}

// MARK: - Battery

public struct PowerReading: Sendable, Equatable {
  public var onAC: Bool
  public var charging: Bool
  /// 0…100.
  public var percent: Int

  public init(onAC: Bool, charging: Bool, percent: Int) {
    self.onAC = onAC
    self.charging = charging
    self.percent = percent
  }
}

/// Turns power-source changes into notes on edges only: the cable plugged in, or the level
/// falling below the low mark on battery (once, re-armed above the mark + 5 or on AC).
public struct BatteryEdges: Sendable {
  public enum Event: Sendable, Equatable {
    case pluggedIn(percent: Int)
    case low(percent: Int)
  }

  public static let lowMark = 10
  private var last: PowerReading?
  private var lowShown = false

  public init() {}

  public mutating func update(_ r: PowerReading) -> Event? {
    defer { last = r }
    if r.onAC || r.percent > Self.lowMark + 5 { lowShown = false }
    guard let prev = last else { return nil }
    if r.onAC && !prev.onAC { return .pluggedIn(percent: r.percent) }
    if !r.onAC && r.percent <= Self.lowMark && !lowShown {
      lowShown = true
      return .low(percent: r.percent)
    }
    return nil
  }
}

// MARK: - Spotify

/// The track Spotify is on, from its `com.spotify.client.PlaybackStateChanged` notification
/// (or the one AppleScript query at start). Position is extrapolated while playing.
public struct NowPlaying: Sendable, Equatable {
  public var trackID: String
  public var title: String
  public var artist: String
  public var duration: TimeInterval
  public var position: TimeInterval
  public var isPlaying: Bool
  /// When `position` was read.
  public var readAt: Date

  public init(
    trackID: String, title: String, artist: String, duration: TimeInterval,
    position: TimeInterval, isPlaying: Bool, readAt: Date
  ) {
    self.trackID = trackID
    self.title = title
    self.artist = artist
    self.duration = duration
    self.position = position
    self.isPlaying = isPlaying
    self.readAt = readAt
  }

  public func position(at now: Date) -> TimeInterval {
    guard isPlaying else { return position }
    return min(duration, max(0, position + now.timeIntervalSince(readAt)))
  }

  /// Parses Spotify's notification; nil when playback stopped (nothing to show).
  public static func spotify(_ info: [AnyHashable: Any], at t: Date) -> NowPlaying? {
    let state = info["Player State"] as? String ?? "Stopped"
    guard state != "Stopped", let id = info["Track ID"] as? String else { return nil }
    let ms = (info["Duration"] as? NSNumber)?.doubleValue ?? 0
    let pos = (info["Playback Position"] as? NSNumber)?.doubleValue ?? 0
    return NowPlaying(
      trackID: id, title: info["Name"] as? String ?? "", artist: info["Artist"] as? String ?? "",
      duration: ms / 1000, position: pos, isPlaying: state == "Playing", readAt: t)
  }

  /// Parses the start-up AppleScript reply: state, name, artist, duration ms, position s, id,
  /// one per line (a decimal comma is accepted). nil when stopped or malformed.
  public static func spotifyScript(_ text: String, at t: Date) -> NowPlaying? {
    let f = text.components(separatedBy: "\n")
    guard f.count >= 6, f[0] != "stopped" else { return nil }
    let num = { (s: String) in Double(s.replacingOccurrences(of: ",", with: ".")) ?? 0 }
    return NowPlaying(
      trackID: f[5], title: f[1], artist: f[2], duration: num(f[3]) / 1000, position: num(f[4]),
      isPlaying: f[0] == "playing", readAt: t)
  }

  /// "1:05" / "12:40".
  public static func clock(_ s: TimeInterval) -> String {
    let v = max(0, Int(s))
    return "\(v / 60):" + String(format: "%02d", v % 60)
  }
}

// MARK: - Shelf

/// Settings > Modules > Shelf > "Remove unpinned items after". Stored as whole days (Int) under
/// `defaultsKey` (app domain); a fresh install (nothing saved) is `.never`, the original
/// behavior: unpinned items stay until the shelf is turned off or the app restarts.
public enum ShelfExpiry: Int, CaseIterable, Sendable {
  case never = 0
  case oneDay = 1
  case threeDays = 3
  case sevenDays = 7

  /// UserDefaults key (app domain), an Int: 0, 1, 3 or 7.
  public static let defaultsKey = "shelf.removeUnpinnedAfterDays"
  /// What an install without a saved choice uses: the original behavior.
  public static let fallback: ShelfExpiry = .never

  /// The stored day count, or the fallback when nothing (or an unknown value) is stored.
  public init(stored: Any?) {
    self = (stored as? Int).flatMap(ShelfExpiry.init(rawValue:)) ?? Self.fallback
  }

  /// How long an unpinned item stays, or nil for `.never` (no expiry check runs at all).
  public var lifetime: TimeInterval? {
    self == .never ? nil : TimeInterval(rawValue) * 24 * 60 * 60
  }

  /// "Never" / "1 day" / "3 days" / "7 days".
  public var title: String {
    switch self {
    case .never: return loc("Never")
    case .oneDay: return loc("1 day")
    case .threeDays: return loc("3 days")
    case .sevenDays: return loc("7 days")
    }
  }

  /// The shelf caption in Settings, true for the chosen options. With the defaults it is the
  /// original caption plus one sentence that pinned items stay (the original text left that out).
  public static func settingsHelp(expiry: ShelfExpiry, deletePinsWhenOff: Bool) -> String {
    var parts = [
      loc("The clipboard is checked once a second; concealed copies from password managers are skipped. The shelf stays in a temporary folder and is deleted when turned off.")
    ]
    if expiry != .never {
      parts.append(loc("Unpinned items are also removed \(expiry.title) after they were added."))
    }
    parts.append(
      deletePinsWhenOff
        ? loc("Turning the shelf off also deletes pinned items.")
        : loc("Pinned items stay on disk; turning the shelf off does not delete them."))
    return parts.joined(separator: " ")
  }
}

/// Settings > Modules > Shelf > "Delete pinned items when the shelf is turned off". Stored as a
/// Bool under `defaultsKey` (app domain); a fresh install (nothing saved) is off, the original
/// behavior: pinned items stay on disk when the shelf is turned off.
public enum ShelfPinsOnOff {
  /// UserDefaults key (app domain), a Bool.
  public static let defaultsKey = "shelf.deletePinsWhenOff"
  /// What an install without a saved choice uses: pins are kept (the original behavior).
  public static let fallback = false

  /// The stored Bool, or the fallback when nothing (or something that is not a Bool) is stored.
  public static func deletesPins(stored: Any?) -> Bool {
    stored as? Bool ?? fallback
  }
}

/// One shelf item: copied text, a copied image (kept as a temp PNG) or a dropped / copied file.
public struct ShelfItem: Sendable, Equatable, Identifiable {
  public enum Kind: Sendable, Equatable {
    case text(String)
    /// PNG in the app's temp folder; `key` identifies the content (dedupe).
    case image(file: URL, key: String, width: Int, height: Int)
    case file(URL)
  }

  public var id: String
  public var kind: Kind
  public var addedAt: Date

  public init(id: String, kind: Kind, addedAt: Date) {
    self.id = id
    self.kind = kind
    self.addedAt = addedAt
  }

  /// Same content = same item (copying it again moves it to the front).
  var dedupeKey: String {
    switch kind {
    case .text(let s): return "t:" + s
    case .image(_, let key, _, _): return "i:" + key
    case .file(let u): return "f:" + u.path
    }
  }

  /// Temp file owned by the shelf (deleted when the item goes).
  public var ownedFile: URL? {
    if case .image(let file, _, _, _) = kind { return file }
    return nil
  }
}

/// The newest `capacity` items, newest first, without duplicates.
public struct Shelf: Sendable, Equatable {
  public static let capacity = 6
  /// Longer copied text is cut (the shelf is for snippets, not documents).
  public static let textLimit = 20_000

  public private(set) var items: [ShelfItem] = []

  public init() {}

  /// Adds `item` at the front. Returns the items that left the shelf (their temp files can go);
  /// a duplicate's old entry is among them only when it owns a different file.
  @discardableResult
  public mutating func add(_ item: ShelfItem) -> [ShelfItem] {
    var gone: [ShelfItem] = []
    if let i = items.firstIndex(where: { $0.dedupeKey == item.dedupeKey }) {
      let old = items.remove(at: i)
      if old.ownedFile != item.ownedFile { gone.append(old) }
    }
    items.insert(item, at: 0)
    while items.count > Self.capacity { gone.append(items.removeLast()) }
    return gone
  }

  @discardableResult
  public mutating func remove(id: String) -> ShelfItem? {
    guard let i = items.firstIndex(where: { $0.id == id }) else { return nil }
    return items.remove(at: i)
  }

  public mutating func clear() -> [ShelfItem] {
    defer { items = [] }
    return items
  }

  /// True once `lifetime` has passed since the item was added (exactly the lifetime counts).
  public static func isExpired(_ item: ShelfItem, at now: Date, lifetime: TimeInterval) -> Bool {
    now.timeIntervalSince(item.addedAt) >= lifetime
  }

  /// Removes the items older than `lifetime` and returns them (their temp files can go).
  @discardableResult
  public mutating func removeExpired(at now: Date, lifetime: TimeInterval) -> [ShelfItem] {
    let gone = items.filter { Self.isExpired($0, at: now, lifetime: lifetime) }
    if !gone.isEmpty { items.removeAll { Self.isExpired($0, at: now, lifetime: lifetime) } }
    return gone
  }

  /// Clipboard types that mean "do not keep this" (password managers, transient data).
  public static let skippedTypes: Set<String> = [
    "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
    "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword",
  ]

  public static func shouldSkip(types: [String]) -> Bool {
    types.contains { skippedTypes.contains($0) }
  }

  /// Text as kept: trimmed of surrounding blank lines, cut at `textLimit`; nil when empty.
  public static func keepText(_ s: String) -> String? {
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return nil }
    return t.count > textLimit ? String(t.prefix(textLimit)) : t
  }
}

// MARK: - Weather (Open-Meteo, no key)

public struct WeatherNow: Sendable, Equatable {
  public var temperature: Double
  public var code: Int
  public var isDay: Bool
  /// Next hours: (time, precipitation probability %).
  public var rainChances: [(Date, Int)]
  public var readAt: Date

  public static func == (a: WeatherNow, b: WeatherNow) -> Bool {
    a.temperature == b.temperature && a.code == b.code && a.isDay == b.isDay
      && a.readAt == b.readAt && a.rainChances.map(\.1) == b.rainChances.map(\.1)
  }

  public init(
    temperature: Double, code: Int, isDay: Bool, rainChances: [(Date, Int)], readAt: Date
  ) {
    self.temperature = temperature
    self.code = code
    self.isDay = isDay
    self.rainChances = rainChances
    self.readAt = readAt
  }

  /// "14°", "-3°" (rounded).
  public var degrees: String { "\(Int(temperature.rounded()))°" }

  /// It is raining / snowing / storming now (WMO codes 51…99).
  public var isWet: Bool { code >= 51 }

  /// The first hour within `window` whose chance reaches `threshold`, while it is dry now.
  public func rainSoon(now: Date, window: TimeInterval = 2 * 3600, threshold: Int = 60)
    -> (Date, Int)?
  {
    guard !isWet else { return nil }
    return rainChances.first {
      $0.0 > now && $0.0.timeIntervalSince(now) <= window && $0.1 >= threshold
    }
  }

  /// Parses `/v1/forecast` (`current=temperature_2m,weather_code,is_day`,
  /// `hourly=precipitation_probability`, `timezone=UTC`, `timeformat=unixtime`).
  public static func openMeteo(_ data: Data, at t: Date) -> WeatherNow? {
    struct Reply: Decodable {
      struct Current: Decodable {
        let temperature_2m: Double
        let weather_code: Int
        let is_day: Int
      }
      struct Hourly: Decodable {
        let time: [Double]
        let precipitation_probability: [Int?]
      }
      let current: Current
      let hourly: Hourly?
    }
    guard let r = try? JSONDecoder().decode(Reply.self, from: data) else { return nil }
    let hours = zip(r.hourly?.time ?? [], r.hourly?.precipitation_probability ?? []).compactMap {
      time, p in p.map { (Date(timeIntervalSince1970: time), $0) }
    }
    return WeatherNow(
      temperature: r.current.temperature_2m, code: r.current.weather_code,
      isDay: r.current.is_day == 1, rainChances: hours, readAt: t)
  }

  /// Localized label and an SF Symbol for a WMO weather code.
  public static func describe(code: Int, isDay: Bool) -> (text: String, symbol: String) {
    switch code {
    case 0: return (loc("Clear sky"), isDay ? "sun.max.fill" : "moon.stars.fill")
    case 1, 2: return (loc("Partly cloudy"), isDay ? "cloud.sun.fill" : "cloud.moon.fill")
    case 3: return (loc("Cloudy"), "cloud.fill")
    case 45, 48: return (loc("Foggy"), "cloud.fog.fill")
    case 51...57: return (loc("Drizzle"), "cloud.drizzle.fill")
    case 61...67, 80...82: return (loc("Rainy"), "cloud.rain.fill")
    case 71...77, 85, 86: return (loc("Snowy"), "cloud.snow.fill")
    case 95...99: return (loc("Stormy"), "cloud.bolt.rain.fill")
    default: return ("", "cloud.fill")
    }
  }
}

/// A place from Open-Meteo's geocoding search.
public struct WeatherPlace: Sendable, Equatable, Codable {
  public var name: String
  public var latitude: Double
  public var longitude: Double

  public init(name: String, latitude: Double, longitude: Double) {
    self.name = name
    self.latitude = latitude
    self.longitude = longitude
  }

  /// First result of `geocoding-api.open-meteo.com/v1/search?name=…&count=1`.
  public static func geocoding(_ data: Data) -> WeatherPlace? {
    struct Reply: Decodable {
      struct R: Decodable {
        let name: String
        let latitude: Double
        let longitude: Double
      }
      let results: [R]?
    }
    guard let r = try? JSONDecoder().decode(Reply.self, from: data), let f = r.results?.first
    else { return nil }
    return WeatherPlace(name: f.name, latitude: f.latitude, longitude: f.longitude)
  }
}

// MARK: - Claude plan usage (from the statusLine payload)

/// Plan limits as Claude Code reports them to the status line (`rate_limits`): the 5-hour and
/// the 7-day window, each a percentage and a reset time (Unix seconds). The main window is
/// chosen automatically: the 5-hour one whenever the input has it (the original behavior), else
/// the weekly one (Claude Code 2.1.325 and later send only `seven_day`); a weekly main window
/// warns only with `WeeklyUsageAlerts` on. Unknown keys are
/// ignored. Only Pro / Max / Ultra subscribers get them, and a window disappears once its reset
/// time has passed.
public struct PlanUsage: Sendable, Equatable {
  public struct Window: Sendable, Equatable {
    public var percent: Double
    public var resetsAt: Date

    public init(percent: Double, resetsAt: Date) {
      self.percent = percent
      self.resetsAt = resetsAt
    }
  }

  public var fiveHour: Window?
  public var sevenDay: Window?
  public var readAt: Date

  public init(fiveHour: Window?, sevenDay: Window?, readAt: Date) {
    self.fiveHour = fiveHour
    self.sevenDay = sevenDay
    self.readAt = readAt
  }

  public enum WindowKind: Sendable, Equatable {
    case fiveHour
    case sevenDay
  }

  /// The main window, which the 80% / 95% notes follow: the 5-hour one when the input has it
  /// (the original), else the weekly one (which warns only with `WeeklyUsageAlerts` on).
  public var primaryKind: WindowKind? {
    fiveHour != nil ? .fiveHour : sevenDay != nil ? .sevenDay : nil
  }

  public var primary: Window? { fiveHour ?? sevenDay }

  /// The ring in the panel band (the original rule): the fuller of the two windows, so with
  /// only the weekly window sent it is the weekly one.
  public var fuller: (kind: WindowKind, window: Window)? {
    let all: [(kind: WindowKind, window: Window)] = [
      fiveHour.map { (.fiveHour, $0) }, sevenDay.map { (.sevenDay, $0) },
    ].compactMap { $0 }
    return all.max { $0.window.percent < $1.window.percent }
  }

  /// Parses the statusLine stdin JSON; nil when it has no usable window.
  public static func statusLine(_ data: Data, at t: Date) -> PlanUsage? {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let limits = root["rate_limits"] as? [String: Any]
    else { return nil }
    func window(_ key: String) -> Window? {
      guard let w = limits[key] as? [String: Any],
        let p = (w["used_percentage"] as? NSNumber)?.doubleValue,
        let r = (w["resets_at"] as? NSNumber)?.doubleValue
      else { return nil }
      return Window(percent: min(100, max(0, p)), resetsAt: Date(timeIntervalSince1970: r))
    }
    let u = PlanUsage(fiveHour: window("five_hour"), sevenDay: window("seven_day"), readAt: t)
    return u.fiveHour == nil && u.sevenDay == nil ? nil : u
  }

  /// This reading, taken after `old`. Every chat writes the same file with the numbers of its
  /// own last reply, so an idle chat brings back an older, lower one. Usage only grows within a
  /// window, so for the same reset time the higher number stays.
  public func keepingHigher(than old: PlanUsage?) -> PlanUsage {
    func pick(_ new: Window?, _ was: Window?) -> Window? {
      guard let new, let was, new.resetsAt == was.resetsAt, was.percent > new.percent else {
        return new
      }
      return was
    }
    return PlanUsage(
      fiveHour: pick(fiveHour, old?.fiveHour), sevenDay: pick(sevenDay, old?.sevenDay),
      readAt: readAt)
  }

  /// Windows still running at `now` (a passed reset means the number is stale).
  public func live(at now: Date) -> PlanUsage {
    PlanUsage(
      fiveHour: fiveHour.flatMap { $0.resetsAt > now ? $0 : nil },
      sevenDay: sevenDay.flatMap { $0.resetsAt > now ? $0 : nil }, readAt: readAt)
  }

  /// The warning mark the main window (`primary`) just reached (80, then 95), or nil. `shown`
  /// holds "<reset>:<mark>" keys already warned for.
  public func newMark(shown: Set<String>) -> (mark: Int, key: String)? {
    guard let w = primary else { return nil }
    for mark in [95, 80] where w.percent >= Double(mark) {
      let key = "\(Int(w.resetsAt.timeIntervalSince1970)):\(mark)"
      return shown.contains(key) ? nil : (mark, key)
    }
    return nil
  }

  /// A note to show for this input at `now`, or nil. The main window is picked from the input
  /// as read; only a running window warns, so a file older than its reset (Claude Code not run
  /// since) shows nothing, and a stale 5-hour window never hands the note to the weekly one.
  /// `weekly` (`WeeklyUsageAlerts`, off by default): whether a weekly main window warns at
  /// all. Off keeps the original behavior, where only the 5-hour window warns.
  public func alert(
    shown: Set<String>, at now: Date, weekly: Bool = WeeklyUsageAlerts.fallback
  ) -> UsageAlert? {
    guard let kind = primaryKind, kind == .fiveHour || weekly else { return nil }
    let live = live(at: now)
    let running = kind == .fiveHour ? live.fiveHour : live.sevenDay
    guard let w = running,
      let m = PlanUsage(fiveHour: nil, sevenDay: w, readAt: readAt).newMark(shown: shown)
    else { return nil }
    return UsageAlert(mark: m.mark, key: m.key, kind: kind, window: w)
  }

  /// The warned keys ("<reset>:<mark>") whose window is still running at `now`; a passed reset
  /// can never warn again, so its keys are dropped and the stored set stays tiny.
  public static func liveWarnings(_ keys: Set<String>, at now: Date) -> Set<String> {
    keys.filter { key in
      guard let reset = key.split(separator: ":").first.flatMap({ Double($0) }) else {
        return false
      }
      return Date(timeIntervalSince1970: reset) > now
    }
  }
}

/// Settings > Modules > "Warn at 80% and 95% of the weekly limit". Stored as a Bool under
/// `defaultsKey` (app domain); a fresh install (nothing saved) is off, the original behavior:
/// only the 5-hour window warns, so a status line that passes only the weekly window
/// (`seven_day`, newer Claude Code) gives no note. The ring in the panel band is not affected.
public enum WeeklyUsageAlerts {
  /// UserDefaults key (app domain), a Bool.
  public static let defaultsKey = "usage.weeklyAlerts"
  /// What an install without a saved choice uses: no weekly notes (the original).
  public static let fallback = false

  /// The stored Bool, or the fallback when nothing (or something that is not a Bool) is stored.
  public static func enabled(stored: Any?) -> Bool {
    stored as? Bool ?? fallback
  }
}

/// An 80% / 95% plan usage note: which window, which mark, and its title (the original texts
/// for the 5-hour window, the weekly ones otherwise).
public struct UsageAlert: Sendable, Equatable {
  public var mark: Int
  /// "<reset>:<mark>", the warned key.
  public var key: String
  public var kind: PlanUsage.WindowKind
  public var window: PlanUsage.Window

  public init(mark: Int, key: String, kind: PlanUsage.WindowKind, window: PlanUsage.Window) {
    self.mark = mark
    self.key = key
    self.kind = kind
    self.window = window
  }

  public var title: String {
    switch kind {
    case .fiveHour:
      return mark >= 95 ? loc("5-hour limit almost used up") : loc("5-hour limit at 80%")
    case .sevenDay:
      return mark >= 95 ? loc("Weekly limit almost used up") : loc("Weekly limit at 80%")
    }
  }
}

// MARK: - Pomodoro

/// Classic Pomodoro cycle: focus, short break, … and a long break after every 4th focus.
public struct Pomodoro: Sendable, Equatable {
  public enum Phase: Sendable, Equatable {
    case focus
    case shortBreak
    case longBreak

    public var isBreak: Bool { self != .focus }
  }

  public var focusMinutes: Int
  public var shortMinutes: Int
  public var longMinutes: Int
  public var roundsBeforeLong: Int
  public private(set) var phase: Phase = .focus
  /// Focus blocks finished in the current set (0…roundsBeforeLong-1 while focusing).
  public private(set) var completed = 0

  public init(focus: Int = 25, short: Int = 5, long: Int = 15, rounds: Int = 4) {
    focusMinutes = focus
    shortMinutes = short
    longMinutes = long
    roundsBeforeLong = max(1, rounds)
  }

  public func minutes(_ p: Phase) -> Int {
    switch p {
    case .focus: return focusMinutes
    case .shortBreak: return shortMinutes
    case .longBreak: return longMinutes
    }
  }

  /// The focus block being worked on or next up, 1-based ("2/4").
  public var round: Int { min(completed, roundsBeforeLong - 1) + 1 }

  /// The current phase is over: moves to the next one and returns it.
  @discardableResult
  public mutating func advance() -> Phase {
    switch phase {
    case .focus:
      completed += 1
      phase = completed >= roundsBeforeLong ? .longBreak : .shortBreak
    case .shortBreak:
      phase = .focus
    case .longBreak:
      completed = 0
      phase = .focus
    }
    return phase
  }

  public mutating func reset() {
    phase = .focus
    completed = 0
  }
}

/// A Pomodoro layout: focus, short break and long break minutes, and the focus blocks before
/// the long break.
public struct PomodoroLayout: Sendable, Equatable, Hashable {
  public var focus: Int
  public var short: Int
  public var long: Int
  public var rounds: Int

  public init(focus: Int, short: Int, long: Int, rounds: Int) {
    self.focus = focus
    self.short = short
    self.long = long
    self.rounds = rounds
  }

  public static let classic = PomodoroLayout(focus: 25, short: 5, long: 15, rounds: 4)
  public static let deep = PomodoroLayout(focus: 50, short: 10, long: 30, rounds: 3)
  public static let ultradian = PomodoroLayout(focus: 90, short: 20, long: 30, rounds: 3)

  /// A fresh cycle of this layout, at its first focus block.
  public var pomodoro: Pomodoro {
    Pomodoro(focus: focus, short: short, long: long, rounds: rounds)
  }
}

/// The Pomodoro shortcut (⌃⌥P) with no timer going opens a chooser under the notch: 1, 2, 3
/// start the built-in layouts, ⏎ the one set in Settings, esc closes it. A number is a one-time
/// pick; it never changes the Settings layout.
public enum PomodoroChooser {
  public enum Name: String, Sendable, Equatable {
    case classic
    case deep
    case ultradian
    /// The Settings layout when it is none of the built-ins (⏎ only, no number).
    case yours
  }

  public struct Row: Sendable, Equatable, Identifiable {
    public var name: Name
    /// Its number key (1…3); nil for the user's own layout.
    public var key: Int?
    public var layout: PomodoroLayout
    /// ⏎ starts it: it is the Settings layout.
    public var isDefault: Bool

    public var id: String { name.rawValue }
  }

  /// The built-in layouts in key order (1, 2, 3).
  public static let builtIns: [(name: Name, layout: PomodoroLayout)] = [
    (.classic, .classic), (.deep, .deep), (.ultradian, .ultradian)
  ]

  /// The chooser's rows: the three built-ins, the one equal to `defaultLayout` marked as the
  /// default; a Settings layout that is none of them adds a 4th row of its own.
  public static func rows(default defaultLayout: PomodoroLayout) -> [Row] {
    var rows = builtIns.enumerated().map { i, b in
      Row(name: b.name, key: i + 1, layout: b.layout, isDefault: b.layout == defaultLayout)
    }
    if !rows.contains(where: \.isDefault) {
      rows.append(Row(name: .yours, key: nil, layout: defaultLayout, isDefault: true))
    }
    return rows
  }

  /// A key the chooser answers.
  public enum Key: Sendable, Equatable {
    /// 1…3 (the number row or the keypad).
    case pick(Int)
    /// Return / Enter: the default.
    case confirm
    case cancel
  }

  /// The chooser key for a key code (physical keys, so it holds on every layout), or nil.
  public static func key(code: UInt16) -> Key? {
    switch code {
    case 18, 83: return .pick(1)  // 1, keypad 1
    case 19, 84: return .pick(2)
    case 20, 85: return .pick(3)
    case 36, 76: return .confirm  // return, enter
    case 53: return .cancel  // escape
    default: return nil
    }
  }

  /// The layout `key` starts (nil: it starts nothing).
  public static func layout(for key: Key, default defaultLayout: PomodoroLayout)
    -> PomodoroLayout?
  {
    switch key {
    case .pick(let n): return builtIns.indices.contains(n - 1) ? builtIns[n - 1].layout : nil
    case .confirm: return defaultLayout
    case .cancel: return nil
    }
  }

  /// What the Pomodoro shortcut does.
  public enum ShortcutAction: Sendable, Equatable {
    case openChooser
    /// Pause / resume the running or paused timer.
    case toggle
    /// A Pomodoro waits between phases: start its next one.
    case nextPhase
  }

  /// Only with no timer going does the shortcut open the chooser; otherwise it does what it
  /// always did: pause / resume, or the waiting Pomodoro's next phase.
  public static func shortcutAction(timer: FocusTimer.State, pomodoroActive: Bool)
    -> ShortcutAction
  {
    switch timer {
    case .idle: return .openChooser
    case .finished: return pomodoroActive ? .nextPhase : .openChooser
    case .running, .paused: return .toggle
    }
  }
}

// MARK: - Timer alarm

/// A timer phase ended (a focus block, a break, a plain timer) and the user has not seen it
/// yet. The notch shows it in violet until they open the notch, click the timer or start the
/// next phase. When its chime is muted (a Focus, silent mode, quiet hours) the trackpad answers
/// a resting finger with pulses instead: the only silent signal that reaches someone away from
/// the screen, since the trackpad pulses only under a touching finger (measured 2026-11-26).
public struct TimerAlarm: Sendable, Equatable {
  /// Touches answer for this long after the end; the violet look stays until seen.
  public static let pulseWindow: TimeInterval = 600
  /// Pulses per answered touch: the first one, at the touch-down itself, is not felt.
  public static let answerPulses = 4
  public static let pulseGap: TimeInterval = 0.12
  /// The answer starts a moment after the touch-down, when the trackpad feels the finger.
  public static let firstPulseDelay: TimeInterval = 0.1

  public var raisedAt: Date
  /// The chime did not play: the trackpad answers touches.
  public var muted: Bool

  public init(raisedAt: Date, muted: Bool) {
    self.raisedAt = raisedAt
    self.muted = muted
  }

  /// Whether the module chime is muted: a Focus or silent mode (`FocusIslands`), or quiet
  /// hours (which mute every ClaudeNotch sound).
  public static func chimeMuted(focusActive: Bool, silentMode: Bool, quietHours: Bool) -> Bool {
    quietHours || !FocusIslands.playsModuleSound(focusActive: focusActive, silentMode: silentMode)
  }

  /// A touch at `now` answers with pulses: only when muted, within `pulseWindow`.
  public func answersTouch(at now: Date) -> Bool {
    muted && now.timeIntervalSince(raisedAt) <= Self.pulseWindow
  }
}

// MARK: - Context window (from the statusLine payload)

/// How much of a session's context window is left, from one statusLine payload
/// (`session_id`, `context_window.remaining_percentage`). A payload without them (a status line
/// that passes only `rate_limits`) gives nil.
public struct ContextLeft: Sendable, Equatable {
  public var sessionID: String
  public var percent: Double

  public init(sessionID: String, percent: Double) {
    self.sessionID = sessionID
    self.percent = percent
  }

  /// The row shows it from here down; a single warning peek fires at `alertMark`.
  public static let showMark: Double = 25
  public static let alertMark: Double = 10

  public static func statusLine(_ data: Data) -> ContextLeft? {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let id = root["session_id"] as? String, !id.isEmpty,
      let cw = root["context_window"] as? [String: Any],
      let p = (cw["remaining_percentage"] as? NSNumber)?.doubleValue
    else { return nil }
    return ContextLeft(sessionID: id, percent: min(100, max(0, p)))
  }

  /// True when this reading crosses `alertMark` downward from `previous` (nil = first reading,
  /// which never alerts: the app may have started with a nearly full session).
  public func crossesAlert(from previous: Double?) -> Bool {
    guard let previous else { return false }
    return previous > Self.alertMark && percent <= Self.alertMark
  }
}
