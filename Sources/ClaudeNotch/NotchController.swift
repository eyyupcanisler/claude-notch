import AppKit
import Carbon.HIToolbox
import ClaudeNotchCore
import Observation
import notify
import os
import SwiftUI

/// Owns the surfaces (one per screen), decides the mode of each (collapsed / peek / expanded),
/// the wings, hover intent, the hotkey and every decision path.
@MainActor
final class NotchController {
  let store: SessionStore
  let ui = NotchUIState()
  let settings = NotchSettings()
  /// Calendar, timer and battery (see `ModuleCenter`).
  private(set) lazy var modules = ModuleCenter(settings: settings)
  private(set) var surfaces: [CGDirectDisplayID: NotchSurface] = [:]
  private var primaryID: CGDirectDisplayID?
  private var activeID: CGDirectDisplayID?
  private var expandedID: CGDirectDisplayID?
  private var wings = WingPlanner()
  /// The next wing change comes from a key press (a global shortcut brought a request back):
  /// it appears at once, without the grow motion (keyboard actions are never animated).
  private var instantWings = false
  private var menu: AppMenuController?
  private var settingsWindow: SettingsWindowController?
  private var hotKeys: HotKeyCenter?
  /// One latch per global shortcut: auto-repeat and a held key never act twice.
  private var latches: [HotKeyRole: GlobalKeyLatch] = [:]
  /// Settings recorders listening right now; the hot keys stay off while any does.
  private var shortcutPauses = 0
  /// Risky request held with the global allow shortcut (decides when the hold completes).
  private var keyHold: (cardID: String, task: Task<Void, Never>)?
  private var nextPeekTask: Task<Void, Never>?
  private var shortcutOpenTask: Task<Void, Never>?
  private var holdHintTask: Task<Void, Never>?
  /// After a decision with the panel closed, the next pending card shows in the wings after
  /// this long.
  static let nextPeekDelay: TimeInterval = 0.5
  private var previousApp: NSRunningApplication?
  /// Fresh key press per keyboard decision (no auto-repeat, key-up between decisions).
  private var keyGate = DecisionKeyGate()
  /// Session whose card was in the slot at the last check (see `syncSlotOrder`).
  private var lastSlotSessionID: String?
  /// How long the ⋯ rule must be on screen before "Always" is accepted.
  static let moreArmDelay: TimeInterval = 0.8

  private var peekTask: Task<Void, Never>?
  private var collapseTask: Task<Void, Never>?
  private var dwellTask: Task<Void, Never>?
  private var armTask: Task<Void, Never>?
  private var hintTask: Task<Void, Never>?
  /// After a chat is hidden or shown again the rows shift under a still pointer: until this
  /// time a click on a row (jump, hide) is dropped, so the second click of a double-click never
  /// hides or opens the chat that slid into place (`store.removalArmDelay`, as for cards).
  private var rowClicksArmedAt = Date.distantPast
  private var pollTimer: Timer?
  private var screenTimer: Timer?
  private var monitors: [Any] = []
  private var observers: [NSObjectProtocol] = []
  private var menuOpen = false
  /// Debug: keeps forced modes (no peek expiry, no hover collapse).
  private var debugFreeze = false
  /// Debug "mode": "collapsed": the marks open at that moment stay off (new ones still show).
  private var debugDroppedMarks: Set<String> = []
  /// Debug: module notes fired since launch, by source (scripts/measure-memory.sh records
  /// whether a calendar reminder fired during a run).
  private var debugNotesFired: [String: Int] = [:]
  /// Debug: pretend the active screen is this display.
  /// Demo recordings stay on the notch screen (the recorded one), wherever the pointer is.
  private var forcedActiveID: CGDirectDisplayID? = NotchSettings.isDemo
    ? NSScreen.screens.first(where: { $0.hasNotch })?.displayID : nil
  /// Debug: Automation status shown instead of the real one (screenshots never ask macOS).
  private var consentOverride: Int32?
  /// Last consent action taken or planned ("request", "open_settings", ...) and whether it was
  /// a dry run.
  private var lastConsent: (action: ConsentAction, dryRun: Bool)?
  /// `/debug/*` and the debug log only with CLAUDE_NOTCH_DEBUG=1.
  static let debugEnabled = ProcessInfo.processInfo.environment["CLAUDE_NOTCH_DEBUG"] == "1"
    || NotchSettings.isDemo

  /// A session finished / asked (sessionID, kind).
  var onAttention: (@MainActor (String, String) -> Void)?
  /// The panel opened (tab titles are refreshed then).
  var onExpand: (@MainActor () -> Void)?

  init(store: SessionStore, accessibility: AccessibilityAccess) {
    self.store = store
    menu = AppMenuController(
      openSettings: { [weak self] in self?.openSettings() },
      consent: { [weak self] in self?.ui.ghosttyConsent ?? .unknown },
      askConsent: { [weak self] in self?.ghosttyConsent(dryRun: false) })
    hotKeys = HotKeyCenter { [weak self] role, pressed in
      self?.hotKeyEvent(role, pressed: pressed)
    }
    wings.markOnly = settings.wingsMarkOnly
    wings.setFocusActive(settings.mode.marksOnly)
    wings.questionMode = settings.questionMode
    registerShortcuts()
    modules.onNote = { [weak self] note in self?.moduleNote(note) }
    // A timer alarm raised while the open panel shows its list is seen at once (the timer's
    // tile is there); not while Quick settings or the chooser cover it.
    modules.timerSeenNow = { [weak self] in
      guard let self else { return false }
      return self.expandedID != nil && !self.panelCovered
    }
    // Likewise a VPN failure: the open list's footer says it at once.
    modules.vpn.panelShowsFooter = { [weak self] in
      guard let self else { return false }
      return self.expandedID != nil && !self.panelCovered
    }
    modules.usage.onContextLow = { [weak self] sid, left in
      guard let self else { return }
      let name = self.store.sessions[sid].map { self.store.displayName(for: $0) } ?? loc("Session")
      self.moduleNote(
        ModuleNote(
          source: .claude, id: "ctx:\(sid)", title: loc("\(name): context almost full"),
          subtitle: loc("Auto-compact soon; run /compact yourself if needed"),
          digits: "\(Int(left.rounded()))", unit: "%", validUntil: Date().addingTimeInterval(600)))
    }
    settingsWindow = SettingsWindowController(
      settings: settings,
      shortcuts: ShortcutBridge(
        set: { [weak self] role, combo in self?.setShortcut(role, combo) },
        reset: { [weak self] in self?.resetShortcuts() },
        applyPreset: { [weak self] preset in self?.applyPreset(preset) ?? [:] },
        pause: { [weak self] paused in self?.pauseShortcuts(paused) },
        registered: { [weak self] role in self?.hotKeys?.isRegistered(role) ?? false }),
      modules: modules, accessibility: accessibility)

    rebuildSurfaces()
    store.onEffect = { [weak self] effect in self?.handle(effect) }
    trackStore()
    trackSettings()
    trackPeekSettings()
    installMonitors()
    observeFocus()
    observeCalls()
    let nc = NotificationCenter.default
    observers.append(
      nc.addObserver(
        forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
      ) { [weak self] _ in
        Task { @MainActor in
          self?.rebuildSurfaces()
          self?.refresh()
        }
      })
    observers.append(
      NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
      ) { [weak self] _ in
        Task { @MainActor in self?.updateActiveScreen() }
      })
    observers.append(
      NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
      ) { [weak self] note in
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        let bundleID = app?.bundleIdentifier
        let ghostty = bundleID == Terminals.ghosttyBundleID
        Task { @MainActor in
          self?.updateActiveScreen()
          if ghostty { self?.refreshConsent() }
          self?.dropHiddenIsland(front: bundleID)
        }
      })
    updateScreenTimer()
    refresh()
    refreshConsent()
  }

  // MARK: - Surfaces

  /// Any session exists: the status line is drawn and the notch / pill reacts.
  /// Any chat the status line shows (hidden chats do not count: with only those, the notch
  /// behaves as with no sessions).
  private var hasSessions: Bool { store.hasVisibleSessions }

  private func makeRoot(_ state: SurfaceState) -> NotchRootView {
    NotchRootView(
      store: store, ui: ui, settings: settings, modules: modules, surface: state,
      actions: makeActions())
  }

  /// Creates / updates / closes surfaces for the current screens and display mode.
  private func rebuildSurfaces() {
    let screens = NSScreen.screens
    guard !screens.isEmpty else { return }
    let notch = screens.first { $0.hasNotch }
    let active = forcedActiveID.flatMap { id in screens.first { $0.displayID == id } }
      ?? ActiveScreen.current()
    var wanted: [(NSScreen, Bool)] = []
    switch settings.displayMode {
    case .notchOnly:
      if let s = notch ?? screens.first { wanted = [(s, true)] }
    case .automatic:
      if let notch {
        wanted = [(notch, true)]
        if let active, active.displayID != notch.displayID { wanted.append((active, false)) }
      } else if let s = active ?? screens.first {
        wanted = [(s, true)]
      }
    case .all:
      let first = notch ?? screens[0]
      wanted = [(first, true)] + screens.filter { $0 != first }.map { ($0, false) }
    }
    var keep: Set<CGDirectDisplayID> = []
    for (screen, primary) in wanted {
      let g = NotchGeometry.make(for: screen)
      keep.insert(g.displayID)
      if let s = surfaces[g.displayID] {
        s.layout(g)
        s.state.isPrimary = primary
      } else {
        surfaces[g.displayID] = NotchSurface(
          geometry: g, isPrimary: primary, makeRoot: { [unowned self] in self.makeRoot($0) })
      }
      surfaces[g.displayID]?.state.restsEmpty = settings.displayMode.restsEmpty(hasNotch: g.hasNotch)
      if primary { primaryID = g.displayID }
    }
    for (id, s) in surfaces where !keep.contains(id) {
      s.close()
      surfaces.removeValue(forKey: id)
    }
    if let e = expandedID, surfaces[e] == nil {
      expandedID = nil
      // The chooser / Quick settings went with their screen: nothing may keep acting as if
      // they were open, and the keyboard mode goes too (as in `collapse`).
      ui.pomoChooser = false
      ui.quickSettings = false
      ui.keyMode = false
      previousApp = nil
    }
    let a = active?.displayID
    activeID = a.flatMap { surfaces[$0] != nil ? $0 : nil } ?? primaryID
    installRightClick()
    updateScreenTimer()
  }

  /// Active screen changed (app activation / slow timer): move the pill. Never while a panel is
  /// open (it must not jump away from the pointer).
  private func updateActiveScreen() {
    // The menu bar can appear / disappear (full-screen space, auto-hide): follow it.
    for screen in NSScreen.screens {
      let g = NotchGeometry.make(for: screen)
      if let s = surfaces[g.displayID], s.state.geometry != g { s.layout(g) }
    }
    guard NSScreen.screens.count > 1, expandedID == nil else { return }
    let id = forcedActiveID ?? ActiveScreen.current()?.displayID
    let current = activeID
    let needsPill = settings.displayMode == .automatic
    if id != current || (needsPill && id.flatMap { surfaces[$0] } == nil) {
      rebuildSurfaces()
      refresh()
    }
  }

  private func updateScreenTimer() {
    let multi = NSScreen.screens.count > 1
    if multi, screenTimer == nil {
      screenTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
        Task { @MainActor in self?.updateActiveScreen() }
      }
    } else if !multi {
      screenTimer?.invalidate()
      screenTimer = nil
    }
  }

  private var peekSurfaceID: CGDirectDisplayID? { activeID ?? primaryID }

  // MARK: - Mode decision

  /// Applies the mode of every surface.
  func refresh() {
    let now = Date()
    syncQuestionPeek()
    // A request or question that arrived while Quick settings cover the list: back to the list.
    if ui.quickSettings, !waitingIDs().isSubset(of: quickSettingsSeen) {
      log("quick settings -> list: a request arrived")
      leaveQuickSettings()
    }
    defer { syncOptionKeys() }
    // The marks follow the store: one goes when its reason is gone (answered, handled, seen),
    // one is added for what opened while the panel was up; the long text of an answered
    // request or an answered terminal question goes too.
    let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    wings.sync(open: openMarks(at: now))
    if let cur = wings.current, cur.kind == .permission,
      cur.cardID.flatMap({ store.card(id: $0) }) == nil
    {
      wings.clear()
    }
    if let cur = wings.current, cur.asking, let sid = cur.sessionIDs.first,
      store.sessions[sid]?.status.kind != "question"
    {
      wings.clear()
    }
    // After the stale-item checks, so a module note waiting behind that item shows now.
    if !debugFreeze { wings.expire(at: now) }
    store.removalArmDelay = SessionStore.removalArmDelay(
      doubleClickInterval: NSEvent.doubleClickInterval)
    if expandedID != nil { wings.clearAll() }
    // A mark whose island is hidden right now (its terminal in front) stays, unseen. Meeting
    // hides everything beside the notch, without dropping it: the marks come back after.
    let shown =
      settings.mode.showsWings
      ? wings.display(at: now) { [unowned self] in self.markShows($0, front: front) } : nil
    if ui.wings != shown { ui.wings = shown }
    if ui.peek != shown?.item { ui.peek = shown?.item }
    let instant = instantWings
    instantWings = false
    validateSelection()
    if let hold = keyHold, shownRequest(at: now)?.cardID != hold.cardID {
      cancelKeyHold(hint: false)
    }
    syncSlotOrder()
    let live = hasSessions
    var changes: [(SurfaceState, NotchMode, Bool, Bool)] = []
    for (id, s) in surfaces {
      let chooser = id == expandedID && ui.pomoChooser
      let mode: NotchMode
      if id == expandedID {
        mode = .expanded
      } else if expandedID == nil, let shown = ui.wings, id == peekSurfaceID,
        Self.wingsFit(shown, s.state.geometry)
      {
        mode = .peek
      } else {
        mode = .collapsed
      }
      let visible = s.state.shows(mode, hasSessions: live)
      if mode == .peek, let shown = ui.wings {
        let side = wingSide(shown, geometry: s.state.geometry)
        if s.state.mode != .peek || instant {
          // Out of the notch: the mode change's spring grows the shape to this width.
          s.state.wingSide = side
        } else if abs(s.state.wingSide - side) > 0.5 {
          // Long text -> mark: the text leaves first, then the wings shrink; a new arrival
          // grows them at once. Each re-targets the spring from where the wings are.
          let shrink = side < s.state.wingSide
          let spring = shrink ? Motion.wings.delay(Motion.wingShrinkDelay) : Motion.wings
          withAnimation(Motion.reduce ? Motion.crossfade : spring) { s.state.wingSide = side }
        }
      }
      if s.state.mode != mode || s.state.visible != visible || s.state.chooser != chooser {
        if mode == .peek && s.state.mode != .peek { s.pointerAtAppear = NSEvent.mouseLocation }
        // Each time it opens, the panel goes to the front of its window level: another app's
        // window at the same level (Superwhisper's sits right under the notch) ordered front
        // since launch would otherwise cover it and take its clicks.
        if mode != .collapsed && s.state.mode != mode { s.panel.orderFrontRegardless() }
        changes.append((s.state, mode, visible, chooser))
        log("mode \(id) \(s.state.mode.rawValue)->\(mode.rawValue) wings=\(ui.wings?.style.rawValue ?? "-")")
      }
    }
    // One spring per transition drives the shape, the material and the line together.
    for (state, mode, visible, chooser) in changes {
      withAnimation(instant && mode == .peek ? nil : Motion.shape(from: state.mode, to: mode)) {
        state.mode = mode
        state.visible = visible
        state.chooser = chooser
      }
    }
    schedulePeekExpiry()
    scheduleArmTick()
    updatePointer()
  }

  /// A screen without a menu bar (full screen, auto-hide) has no band to grow into: the wings
  /// would sit on the app's content, so there they show only an item's 4 s, as a mark, and no
  /// lingering mark (the status line still marks the session).
  private static func wingsFit(_ shown: WingDisplay, _ g: NotchGeometry) -> Bool {
    g.bandHeight > 0 || shown.item != nil
  }

  /// Width of each wing for `shown` on a screen: the long text's width while it has one (never
  /// on a screen without a menu bar), else the mark's.
  private func wingSide(_ shown: WingDisplay, geometry g: NotchGeometry) -> CGFloat {
    if shown.style == .long, g.bandHeight > 0, let item = shown.item,
      let text = WingText.make(item, store: store)
    {
      return text.side(g)
    }
    return WingMetrics.sideWidth(
      style: .mark, leftContent: 0, rightContent: 0, notchWidth: g.notchWidth,
      screenWidth: g.screenFrame.width)
  }

  /// Everything that still waits for the user, as marks (`WingPlanner.sync`): one per pending
  /// permission card, and each session's question, plan or wait (`WingPlanner.openMark`). The
  /// planner keeps the arrival time of a mark it already has.
  private func openMarks(at now: Date) -> [WingMark] {
    var open = store.pending.map {
      WingMark(kind: .permission, sessionID: $0.sessionID, cardID: $0.id, since: $0.createdAt)
    }
    for session in store.sessions.values {
      if let mark = WingPlanner.openMark(
        sessionID: session.id, statusKind: session.status.kind,
        heldQuestion: store.question(for: session.id) != nil,
        // Quiet keeps every mark (each blocks Claude); the narrower rule of the old silent
        // mode (`silent`, questions only) is no longer used.
        questionMode: settings.questionMode, silent: false, since: now)
      {
        open.append(mark)
      }
    }
    guard !debugDroppedMarks.isEmpty else { return open }
    debugDroppedMarks.formIntersection(open.map(\.id))
    return open.filter { !debugDroppedMarks.contains($0.id) }
  }

  /// Whether an open mark may show right now: hidden (not dropped) while its island would be,
  /// e.g. its session's terminal is in front (`TerminalIslands`). It shows again once the user
  /// leaves that terminal, until it is handled. (Every open mark blocks Claude, so Quiet never
  /// hides one; Meeting hides them all in `refresh`, and they come back after it.)
  private func markShows(_ mark: WingMark, front: String?) -> Bool {
    guard let sid = mark.sessionID else { return true }
    let kind = WingPlanner.islandKind(
      of: mark, statusKind: store.sessions[sid]?.status.kind,
      heldQuestion: store.question(for: sid) != nil)
    return kind.map { islandShows($0, for: sid, front: front) } ?? true
  }

  private func validateSelection() {
    let ids = Set(store.pending.map(\.id))
    if let sel = ui.selectedCardID, !ids.contains(sel) { ui.selectedCardID = nil }
    if !ui.openedCards.isSubset(of: ids) { ui.openedCards.formIntersection(ids) }
    if let m = ui.moreCardID, !ids.contains(m) { ui.moreCardID = nil }
    if !ui.readToEnd.isSubset(of: ids) { ui.readToEnd.formIntersection(ids) }
    if ui.detailPage.keys.contains(where: { !ids.contains($0) }) {
      ui.detailPage = ui.detailPage.filter { ids.contains($0.key) }
    }
    if !ui.ruleRead.isSubset(of: ids) { ui.ruleRead.formIntersection(ids) }
    if ui.rulePage.keys.contains(where: { !ids.contains($0) }) {
      ui.rulePage = ui.rulePage.filter { ids.contains($0.key) }
    }
    if !ui.readTrigger.isEmpty {
      ui.readTrigger = ui.readTrigger.filter { entry in
        ids.contains(String(entry.key.drop(while: { $0 != ":" }).dropFirst()))
      }
    }
    if let s = ui.selectedSessionID, store.sessions[s] == nil || store.sessions[s]?.hidden == true {
      ui.selectedSessionID = nil
    }
  }

  private func schedulePeekExpiry() {
    peekTask?.cancel()
    // Only the 4 s phase is timed; a lingering mark goes when what it stands for is handled.
    guard let until = wings.nextChange, !debugFreeze else {
      return
    }
    let delay = max(0.05, until.timeIntervalSinceNow + 0.02)
    peekTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(delay))
      guard !Task.isCancelled else { return }
      self?.refresh()
    }
  }

  /// Re-renders the card buttons the moment the newest card becomes clickable.
  private func scheduleArmTick() {
    armTask?.cancel()
    let times = store.pending.map { store.armedAt($0) } + [ui.pagerArmedAt, ui.moreArmedAt]
    guard let latest = times.max() else { return }
    let delay = latest.timeIntervalSinceNow
    guard delay > 0 else { return }
    armTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(delay + 0.03))
      guard !Task.isCancelled, let self else { return }
      self.ui.tick = Date()
    }
  }

  enum ExpandReason {
    case hover
    case hotkey
    case click
  }

  func expand(_ id: CGDirectDisplayID, reason: ExpandReason) {
    // The chooser holds the keyboard on its own screen: a hover elsewhere does not move it.
    if ui.pomoChooser, let e = expandedID, e != id { return }
    for s in surfaces.values where s.state.primed { s.state.primed = false }
    guard surfaces[id] != nil else { return }
    collapseTask?.cancel()
    collapseTask = nil
    let opening = expandedID != id
    let slotBefore = opening ? nil : RowKind.slotCard(store: store, ui: ui)?.id
    // The permission in the wings: a panel opened from them shows the same request, never
    // another one the user did not read.
    let peekCard = wings.current.flatMap { $0.kind == .permission ? $0.cardID : nil }
      .flatMap { store.card(id: $0)?.id }
    if reason == .hotkey {
      ui.selectedCardID = store.pending.first?.id
    } else if opening, let peekCard {
      ui.selectedCardID = peekCard
    } else if ui.selectedCardID == nil {
      ui.selectedCardID = store.pending.first?.id
    }
    if opening {
      expandedID = id
      // Opening the notch (any way) is seeing a waiting timer alarm, and a VPN failure (its
      // red lock goes; the panel's footer still says it).
      modules.acknowledgeTimerAlarm()
      modules.vpn.markSeen()
      wings.clearAll()
      freezeOrder()
      onExpand?()
    }
    if reason == .hotkey {
      ui.selectedSessionID = store.pending.first?.sessionID ?? store.panelOrder.first?.id
    }
    // A card that just came on screen (the panel opened with it, or another one took the
    // slot) waits the new-card delay before any button, key or global shortcut decides it.
    if let slot = RowKind.slotCard(store: store, ui: ui)?.id, opening || slot != slotBefore {
      ui.pagerArmedAt = max(
        ui.pagerArmedAt, Date().addingTimeInterval(SessionStore.armDelayNew))
      scheduleArmTick()
    }
    if reason == .hover { NSHapticFeedbackManager.defaultPerformer.perform(.alignment,
      performanceTime: .now) }
    refresh()
    refreshConsent()
  }

  /// A click on the wings (the old island click): a terminal-only question goes to its
  /// session's terminal tab; anything else opens the panel, on the clicked request when it is
  /// a permission.
  private func wingTap(_ id: CGDirectDisplayID) {
    let target = ui.wings?.target
    if let t = target, t.asking, let sid = t.sessionID,
      store.sessions[sid]?.status.kind == "question"
    {
      Task { @MainActor in _ = await focus(sessionID: sid) }
      return
    }
    if expandedID != id, let cardID = target?.cardID, store.card(id: cardID) != nil {
      ui.selectedCardID = cardID
      ui.selectedSessionID = store.card(id: cardID)?.sessionID
    }
    expand(id, reason: .click)
  }

  func collapse() {
    log("collapse key=\(ui.keyMode)")
    collapseTask?.cancel()
    collapseTask = nil
    let wasKey = ui.keyMode
    expandedID = nil
    ui.keyMode = false
    ui.pomoChooser = false
    ui.quickSettings = false
    ui.shortcutOpen = false
    shortcutOpenTask?.cancel()
    shortcutOpenTask = nil
    keyGate.reset()
    ui.frozenOrder = nil
    ui.frozenRich = []
    // A drag cannot outlive the panel (its row is gone with it).
    ui.draggingRowID = nil
    ui.moreCardID = nil
    ui.shelfOpen = false
    ui.vpnRevealed = false
    for s in surfaces.values { s.intent.reset() }
    if wasKey { restoreFocus() }
    refresh()
  }

  /// Freezes the list (order, row shapes, whether the card slot exists) while the pointer is
  /// over the panel or the keyboard drives it.
  private func freezeOrder() {
    let order = store.panelOrder
    ui.frozenOrder = order.map(\.id)
    ui.frozenRich = Set(order.filter { store.needsAttention($0) }.map(\.id))
    ui.slotFrozenEmpty = store.pending.isEmpty
    lastSlotSessionID = RowKind.slotCard(store: store, ui: ui)?.sessionID
  }

  /// The card slot shows another session's card now: while the order is frozen, that session
  /// and the one that left the slot swap places in the list, so the rows under the pointer stay
  /// where they were (no "Show card" slides under a stationary pointer).
  private func syncSlotOrder() {
    let slot = RowKind.slotCard(store: store, ui: ui)?.sessionID
    defer { lastSlotSessionID = slot }
    guard let frozen = ui.frozenOrder, let old = lastSlotSessionID, let new = slot, old != new
    else { return }
    let swapped = SessionStore.swapFrozen(frozen, old, new)
    if swapped != frozen { ui.frozenOrder = swapped }
  }

  /// Opens / closes the ⋯ section of a card; opening arms "Always" only after a moment.
  private func setMore(_ id: String?) {
    ui.moreCardID = id
    if id != nil {
      ui.moreArmedAt = Date().addingTimeInterval(Self.moreArmDelay)
      scheduleArmTick()
    }
  }

  // MARK: - Pointer / hover intent

  private func installMonitors() {
    let global = NSEvent.addGlobalMonitorForEvents(
      matching: [.mouseMoved, .leftMouseDragged, .leftMouseUp, .leftMouseDown]
    ) { [weak self] event in
      // Synchronous (monitors run on the main thread): the click-through state must not lag
      // the pointer by a Task hop, or a click just beside the notch lands on the panel.
      guard let self else { return }
      MainActor.assumeIsolated {
        if event.type == .leftMouseDown {
          self.missedPress(at: NSEvent.mouseLocation)
        } else {
          self.updatePointer()
        }
      }
    }
    let local = NSEvent.addLocalMonitorForEvents(
      matching: [.mouseMoved, .mouseEntered, .mouseExited]
    ) { [weak self] event in
      guard let self else { return event }
      MainActor.assumeIsolated { self.updatePointer() }
      return event
    }
    let keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) {
      [weak self] event in
      guard let self else { return event }
      return MainActor.assumeIsolated { self.handleKey(event) } ? nil : event
    }
    monitors = [global, local, keys].compactMap { $0 }
  }

  /// The poll timer only runs while something is open, a dwell or re-check is pending, or a
  /// panel takes clicks (moves over our own window reach neither monitor reliably); a
  /// collapsed, idle notch costs nothing but the mouse monitor.
  private func updatePollTimer() {
    // A lingering mark alone needs no timer: the global monitor sees the pointer arrive, and
    // once it is over the wings the panel takes events (then the timer runs).
    let timedWings = ui.wings?.item != nil
    let needed = surfaces.values.contains {
      $0.state.mode == .expanded || ($0.state.mode == .peek && timedWings)
        || $0.intent.dwellStart != nil || $0.intent.recheckPending
        || !$0.panel.ignoresMouseEvents
    }
    if needed, pollTimer == nil {
      pollTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
        guard let self else { return }
        MainActor.assumeIsolated { self.updatePointer() }
      }
    } else if !needed, let t = pollTimer {
      t.invalidate()
      pollTimer = nil
    }
  }

  func updatePointer() {
    clearStaleRowDrag()
    let p = NSEvent.mouseLocation
    let now = Date()
    let ears = modules.earsVisible
    for s in surfaces.values {
      let live = hasSessions && !s.state.restsEmpty
      let g0 = s.state.geometry
      let pill = modules.timerPill(on: g0) && !s.state.restsEmpty
      let timerEar = g0.hasNotch || live ? modules.timerEar(on: g0, at: now) : 0
      let spotifyLeft = ears && (g0.hasNotch || live) && s.state.mode == .collapsed
      let roundEar = timerEar > 0
        ? modules.roundEar(
          on: g0, reach: s.state.mode == .peek ? s.state.wingSide : 0, spotifyLeft: spotifyLeft)
        : 0
      let vpnEar = vpnEarWidth(on: g0, live: live)
      let clasp = vpnClasp(on: s)
      let rects = s.hitRects(
        hasSessions: live, pill: pill, ears: ears && (g0.hasNotch || live),
        fullEars: modules.earsFull || !g0.hasNotch, timerEar: timerEar, roundEar: roundEar,
        vpnEar: vpnEar, vpnClasp: clasp)
      if let start = s.pointerAtAppear, hypot(p.x - start.x, p.y - start.y) > 2 {
        s.pointerAtAppear = nil
      }
      // Only the drawn shape takes clicks: the notch (+ line), the island, the open panel.
      // The menu-bar band beside the notch never does unless the panel is expanded.
      let inside = rects.contains { $0.contains(p) }
      // A row being dragged keeps the panel's events until the button comes up, wherever the
      // pointer goes.
      let clickable = (inside && s.pointerAtAppear == nil) || ui.draggingRowID != nil
      if s.panel.ignoresMouseEvents == clickable { s.panel.ignoresMouseEvents = !clickable }
      if menuOpen { continue }
      let g = s.state.geometry
      let top = g.screenFrame.maxY
      let notchMinX = g.screenFrame.midX - g.notchWidth / 2
      let notchMaxX = g.screenFrame.midX + g.notchWidth / 2
      switch s.state.mode {
      case .collapsed:
        // Hover target: the notch plus the status line under it.
        let depth = NotchMetrics.collapsedDepth(g, sessions: live, pill: pill)
        let fired = s.intent.update(
          point: p, at: now, minX: notchMinX, maxX: notchMaxX, top: top, bottom: top - depth)
        let primed = s.intent.dwellStart != nil
          && s.isLive(hasSessions: live, pill: pill, timerEar: timerEar, vpnEar: vpnEar)
        if s.state.primed != primed {
          withAnimation(Motion.reduce ? nil : Motion.prime) { s.state.primed = primed }
        }
        // Open-on-hover off: the dwell still primes the swell (the notch is clickable) but
        // never opens the panel; the intent is left as is, so the swell holds while it rests.
        if fired, settings.openOnHover,
          s.isLive(hasSessions: live, pill: pill, timerEar: timerEar, vpnEar: vpnEar)
        {
          s.intent.reset()
          expand(s.displayID, reason: .hover)
          return
        }
        if !fired, s.intent.dwellStart != nil || s.intent.recheckPending { scheduleDwellCheck() }
      case .peek:
        // The pointer over the wings keeps their text up (a lingering mark has no timer).
        if inside, ui.wings?.item != nil {
          let before = wings.nextChange
          wings.hold(at: now)
          // Re-armed only when the end moved (not on every poll).
          if wings.nextChange != before { schedulePeekExpiry() }
        }
        // Dwelling on the notch between the wings opens the panel.
        let fired = s.intent.update(
          point: p, at: now, minX: notchMinX, maxX: notchMaxX, top: top,
          bottom: top - g.notchHeight)
        if fired, settings.openOnHover {
          s.intent.reset()
          expand(s.displayID, reason: .hover)
          return
        }
        if s.intent.dwellStart != nil || s.intent.recheckPending { scheduleDwellCheck() }
      case .expanded:
        let near = s.boundingRect(hasSessions: live, vpnClasp: clasp)
          .insetBy(dx: -6, dy: -6).contains(p)
        // Freeze the list while the pointer is over it; a pinned panel the pointer left
        // follows the live order again.
        // The pointer reached a panel a shortcut opened: from now on it closes like any other.
        if near, ui.shortcutOpen {
          ui.shortcutOpen = false
          shortcutOpenTask?.cancel()
          shortcutOpenTask = nil
        }
        if near, ui.frozenOrder == nil {
          freezeOrder()
        } else if !near, ui.pinned, !ui.keyMode, ui.frozenOrder != nil {
          ui.frozenOrder = nil
          ui.frozenRich = []
        }
        if near {
          collapseTask?.cancel()
          collapseTask = nil
        } else if !ui.pinned && !ui.keyMode && !ui.shortcutOpen && !debugFreeze
          && ui.draggingRowID == nil
        {
          // Closes the moment the pointer leaves (the 6 pt margin above forgives brushing the
          // edge); it used to wait 400 ms first, which read as lag.
          collapse()
          return
        }
      }
    }
    updatePollTimer()
  }

  /// Width of the VPN lock's ear beside the notch on `g` (0: none), as `NotchRootView` draws it:
  /// a look to show (`ModuleCenter.vpnEarLook`), a menu bar to sit in, and a notch or a pill;
  /// never tucked (`VPNLockEar`).
  private func vpnEarWidth(on g: NotchGeometry, live: Bool) -> CGFloat {
    guard g.hasNotch || live, g.bandHeight > 0, modules.vpnEarLook != nil else { return 0 }
    return VPNLockEar.width
  }

  /// The open panel on `s` shows the VPN clasp below its edge (the list, with a VPN footer).
  private func vpnClasp(on s: NotchSurface) -> Bool {
    s.state.mode == .expanded && !ui.quickSettings && !s.state.chooser
      && modules.vpnFooter(revealed: false) != nil
  }

  private func scheduleDwellCheck() {
    guard dwellTask == nil else { return }
    dwellTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(Int(HoverIntent.dwell * 1000) + 20))
      guard let self else { return }
      self.dwellTask = nil
      self.updatePointer()
    }
  }

  // MARK: - Hotkey and keyboard

  private func hotKeyPressed() {
    if expandedID != nil, ui.keyMode {
      collapse()
      return
    }
    guard let id = activeID ?? primaryID, let s = surfaces[id] else { return }
    let front = NSWorkspace.shared.frontmostApplication
    if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
      previousApp = front
    }
    ui.keyMode = true
    keyGate.reset()
    ui.keysArmedAt = Date().addingTimeInterval(0.35)
    expand(id, reason: .hotkey)
    s.panel.onResignKey = { [weak self] in self?.panelResignedKey() }
    s.panel.makeKeyAndOrderFront(nil)
  }

  // MARK: - Global shortcuts (⌃⌥Y / ⌃⌥N / ⌃⌥Space)

  /// Every Carbon hot key event (and the debug route) comes through here. A key acts once per
  /// physical press: Pressed events while it is down (auto-repeat) are dropped.
  func hotKeyEvent(_ role: HotKeyRole, pressed: Bool) {
    // A recorder is listening: nothing is global until it stops.
    guard shortcutPauses == 0 else { return }
    if pressed {
      guard latches[role, default: GlobalKeyLatch()].pressed(at: Date()) else {
        log("hotkey \(role) repeat")
        return
      }
    } else {
      guard latches[role, default: GlobalKeyLatch()].released() else { return }
    }
    log("hotkey \(role) \(pressed ? "down" : "up")")
    // Under the chooser no card or question is on screen: the decision keys do nothing (not
    // even a hidden reveal or selection change). Over Quick settings they bring the list back,
    // so the request shows; they decide nothing.
    if panelCovered, role == .allow || role == .deny {
      if pressed, ui.quickSettings, !ui.pomoChooser {
        leaveQuickSettings()
        refresh()
      }
      return
    }
    // A question on screen and no permission request: Y sends / goes on, N hands it to the
    // terminal, 1…4 pick. A permission request on screen always keeps Y / N.
    if let q = shownQuestion(), shownRequest(at: Date()) == nil {
      switch role {
      case .allow:
        if pressed { questionNext(q.id) }
        return
      case .deny:
        if pressed, questionArmed(q.id) { releaseQuestion(q.id) }
        return
      default:
        if let i = role.optionIndex {
          if pressed { pickOption(q.id, i) }
          return
        }
      }
    }
    if role.optionIndex != nil { return }
    switch role {
    case .panel: if pressed { hotKeyPressed() }
    case .allow: globalShortcut(.allow, pressed ? .down : .up)
    case .deny: globalShortcut(.deny, pressed ? .down : .up)
    case .jump: if pressed { jumpHotKey() }
    case .timer: if pressed { timerHotKey() }
    case .shelf: if pressed { shelfHotKey() }
    case .option1, .option2, .option3, .option4: break
    }
  }

  /// ⌃⌥J: the terminal tab of the session that needs the user most (same path as a row
  /// click); nothing waits: nothing happens.
  private func jumpHotKey() {
    guard let sid = store.jumpTarget else { return }
    log("jump -> \(sid)")
    Task { @MainActor in _ = await focus(sessionID: sid) }
  }

  /// ⌃⌥P: no timer going → the Pomodoro chooser opens (a second ⌃⌥P closes it); running /
  /// paused → pause / resume; a finished Pomodoro phase → the next one. A note says so only
  /// when no screen shows the timer.
  private func timerHotKey() {
    guard settings.timerEnabled else { return }
    if ui.pomoChooser {
      collapse()
      return
    }
    switch PomodoroChooser.shortcutAction(
      timer: modules.timer.state, pomodoroActive: modules.pomodoro != nil)
    {
    case .openChooser:
      openPomodoroChooser(makeKey: !debugKeyless)
      return
    case .nextPhase: modules.startNextPhase()
    case .toggle: modules.toggleTimer()
    }
    timerKeyNote()
  }

  /// After the Pomodoro shortcut or a chooser pick changed the timer.
  private func timerKeyNote() {
    // The timer's ear (or the notch's timer extension) already shows the change: the icon
    // turns to a pause sign and the time dims. A note would slide the wings out over it, so it
    // comes only when no screen shows the timer.
    let shown = surfaces.values.contains { s in
      s.state.visible && !s.state.restsEmpty && (modules.timerEar(on: s.state.geometry) > 0
        || modules.timerPill(on: s.state.geometry))
    }
    guard !shown else { return }
    let t = modules.timer
    let title: String = {
      switch t.state {
      case .paused: return loc("Timer paused")
      default: return modules.pomodoro?.phase.isBreak == true ? loc("Break in progress") : loc("Focus started")
      }
    }()
    moduleNote(
      ModuleNote(
        source: .timer, id: "timerkey:\(Date().timeIntervalSince1970)", title: title,
        subtitle: loc("\(settings.shortcut(.timer).display) pauses / resumes"),
        digits: DotClock.countdown(t.remaining(at: Date())),
        validUntil: Date().addingTimeInterval(5)))
  }

  /// The Pomodoro chooser: a small card under the notch that holds the keyboard, like the panel
  /// ⌃⌥Space opens (an open panel closes first; the chooser takes its place). 1, 2, 3, ⏎, esc
  /// or a click; the app in front gets the keyboard back when it closes.
  private func openPomodoroChooser(makeKey: Bool = true) {
    // The card opens at its rows' height (a custom default adds a 4th row).
    let rows = PomodoroChooser.rows(default: settings.pomoLayout).count
    for s in surfaces.values { s.state.chooserHeight = PomodoroChooserView.height(rows: rows) }
    // The panel already holds the keyboard (⌃⌥Space): it turns into the chooser in place, so
    // the keyboard is not handed back and taken again, and the app to return to is kept.
    if expandedID != nil, ui.keyMode {
      ui.pomoChooser = true
      keyGate.reset()
      refresh()
      return
    }
    if expandedID != nil { collapse() }
    guard let id = activeID ?? primaryID, let s = surfaces[id] else { return }
    let front = NSWorkspace.shared.frontmostApplication
    if makeKey, front?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
      previousApp = front
    }
    ui.pomoChooser = true
    ui.keyMode = true
    keyGate.reset()
    expand(id, reason: .hotkey)
    guard makeKey else { return }
    s.panel.onResignKey = { [weak self] in self?.panelResignedKey() }
    s.panel.makeKeyAndOrderFront(nil)
  }

  /// A chooser pick (key or click): that layout starts for this cycle only, the chooser closes.
  private func pickPomodoro(_ layout: PomodoroLayout) {
    guard ui.pomoChooser else { return }
    log("pomodoro pick \(layout.focus)/\(layout.short)")
    modules.startPomodoro(layout)
    collapse()
    timerKeyNote()
  }

  /// A key-down while the chooser holds the keyboard. Every key is taken (no beep, nothing
  /// reaches the panel behind it); only 1, 2, 3, ⏎ and esc act.
  private func chooserKey(_ keyCode: UInt16) {
    guard let key = PomodoroChooser.key(code: keyCode) else { return }
    if let layout = PomodoroChooser.layout(for: key, default: settings.pomoLayout) {
      pickPomodoro(layout)
    } else if key == .cancel {
      collapse()
    }
  }

  /// ⌃⌥V: the newest shelf item back on the clipboard (then ⌘V / ⌃V where you are).
  private func shelfHotKey() {
    guard settings.shelfEnabled, let item = modules.shelf.shelf.items.first else { return }
    modules.shelf.copy(item)
    let what: String
    switch item.kind {
    case .text(let s): what = TextShortener.oneLine(s, limit: 60)
    case .image(_, _, let w, let h): what = loc("Image · \(String(w))×\(String(h))")
    case .file(let u): what = u.lastPathComponent
    }
    moduleNote(
      ModuleNote(
        source: .shelf, id: "shelfkey:\(item.id):\(Date().timeIntervalSince1970)",
        title: loc("Copied to the clipboard"), subtitle: what, validUntil: Date().addingTimeInterval(5)))
  }

  /// The request the user sees right now: the open panel's card, or the permission whose text
  /// the wings show (their 4 s phase). nil when none is on screen (only a mark shows, the
  /// wings went back, the slot is empty).
  private func shownRequest(at now: Date = Date()) -> ShownRequest? {
    // The chooser or Quick settings cover the panel: no card is on screen for ⌃⌥Y / ⌃⌥N.
    if panelCovered { return nil }
    if let e = expandedID, surfaces[e]?.state.mode == .expanded {
      guard let card = RowKind.slotCard(store: store, ui: ui) else { return nil }
      let opened = ui.openedCards.contains(card.id)
      let read = opened && ui.readToEnd.contains(card.id)
      return ShownRequest(
        cardID: card.id, inPeek: false, armed: isArmed(card, at: now), risky: card.risk != nil,
        fullyVisible: !card.needsExpansion || read, opened: opened)
    }
    guard expandedID == nil, let shown = ui.wings, shown.style == .long,
      let item = shown.item, item.kind == .permission,
      let id = item.cardID, let card = store.card(id: id),
      let sid = peekSurfaceID, let surface = surfaces[sid], surface.state.mode == .peek,
      surface.state.geometry.bandHeight > 0
    else { return nil }
    return ShownRequest(
      cardID: id, inPeek: true, armed: isArmed(card, at: now), risky: card.risk != nil,
      fullyVisible: wingShowsWhole(card))
  }

  /// The right wing shows `card` whole on the wings' screen: its line is the whole request
  /// (`fitsWing`) and, measured with the wing's font, fits the wing there (a narrow screen has
  /// narrower wings; a risky request's wing also holds the hold ring).
  private func wingShowsWhole(_ card: PendingPermission) -> Bool {
    guard card.fitsWing, let sid = peekSurfaceID, let g = surfaces[sid]?.state.geometry
    else { return false }
    return WingText.permission(card, store: store).showsWholeRight(g)
  }

  /// Global shortcuts: the card delays, and the key delay (panel just opened by ⌃⌥Space, a
  /// card just removed).
  private func isArmed(_ card: PendingPermission, at now: Date) -> Bool {
    store.isArmed(card) && now >= ui.pagerArmedAt && now >= ui.keysArmedAt
  }

  private func globalShortcut(_ key: ShortcutKey, _ phase: ShortcutPhase) {
    let action = GlobalShortcutPolicy.action(
      key: key, phase: phase, shown: shownRequest(), oldestPending: store.pending.first?.id,
      holding: keyHold?.cardID)
    log("shortcut \(key.rawValue) \(phase.rawValue) -> \(action)")
    if phase == .down, action != .ignore, !settings.shortcutHintSeen {
      settings.shortcutHintSeen = true
    }
    switch action {
    case .ignore:
      break
    case .reveal(let id):
      reveal(id)
    case .openFull(let id):
      openFull(id)
    case .pageDown(let id):
      ui.detailPage[id, default: 0] += 1
    case .holdStart(let id):
      startKeyHold(id)
    case .holdCancel:
      cancelKeyHold(hint: true)
    case .allow(let id):
      decide(id, .allow, source: .global)
    case .deny(let id):
      decide(id, .deny(message: PermissionDecision.defaultDenyMessage), source: .global)
    }
  }

  /// Nothing was on screen: bring the oldest request back (its text in the wings, or the
  /// panel's slot) and decide nothing. The next press decides once the new-card delay is over.
  /// With "mark only" or a Focus on, the wings would only bring back a mark (nothing to read),
  /// so the panel opens on the request instead.
  private func reveal(_ id: String) {
    guard let card = store.card(id: id) else { return }
    nextPeekTask?.cancel()
    if expandedID != nil {
      ui.slotFrozenEmpty = false
      selectCard(id)
      ui.selectedSessionID = card.sessionID
      ui.pagerArmedAt = max(ui.pagerArmedAt, Date().addingTimeInterval(SessionStore.armDelayNew))
      scheduleArmTick()
      refresh()
    } else if !wings.showsText || !peekScreenHasBand {
      openFull(id)
    } else {
      instantWings = true
      showPeek(card)
    }
  }

  /// The wings' screen shows a menu bar (the wings can carry text there).
  private var peekScreenHasBand: Bool {
    peekSurfaceID.flatMap { surfaces[$0]?.state.geometry.bandHeight }.map { $0 > 0 } ?? false
  }

  /// The shown text is not all on screen: the panel opens on that card with its full text
  /// (never key, the user's app keeps the keyboard). A later press can allow it.
  private func openFull(_ id: String) {
    guard let card = store.card(id: id) else { return }
    if card.needsExpansion { ui.openedCards.insert(id) }
    ui.pagerArmedAt = max(ui.pagerArmedAt, Date().addingTimeInterval(SessionStore.armDelayNew))
    if expandedID == nil, let target = peekSurfaceID {
      ui.selectedCardID = id
      ui.selectedSessionID = card.sessionID
      ui.shortcutOpen = true
      expand(target, reason: .click)
      scheduleShortcutPanelTimeout()
    }
    scheduleArmTick()
    refresh()
  }

  /// A panel a shortcut opened, never reached by the pointer, closes after the "Keep the
  /// panel open when a shortcut opens it" time (the request stays pending, its mark in the
  /// wings).
  private func scheduleShortcutPanelTimeout() {
    shortcutOpenTask?.cancel()
    guard let seconds = settings.peekDuration.seconds else { return }
    shortcutOpenTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(seconds))
      guard !Task.isCancelled, let self, self.ui.shortcutOpen, !self.debugFreeze else { return }
      self.collapse()
    }
  }

  /// Risky request: the allow shortcut must stay down for the hold time (ring on Allow, or on
  /// the right wing). The wings' text stays up for the whole hold.
  private func startKeyHold(_ id: String) {
    cancelKeyHold(hint: false)
    if expandedID == nil {
      wings.hold(at: Date(), seconds: GlobalShortcutPolicy.holdDuration + 0.5)
      schedulePeekExpiry()
    }
    ui.holdHintCardID = nil
    ui.keyHoldCardID = id
    ui.holdProgress[id] = 0
    withAnimation(.linear(duration: GlobalShortcutPolicy.holdDuration)) {
      ui.holdProgress[id] = 1
    }
    let task = Task { [weak self] in
      try? await Task.sleep(for: .seconds(GlobalShortcutPolicy.holdDuration))
      guard !Task.isCancelled, let self, self.keyHold?.cardID == id else { return }
      self.keyHold = nil
      self.ui.keyHoldCardID = nil
      self.ui.holdProgress[id] = nil
      // Still down, still the request on screen: the single decision path re-checks it all.
      guard self.latches[.allow]?.isDown == true else { return }
      self.decide(id, .allow, source: .globalHold)
    }
    keyHold = (id, task)
  }

  private func cancelKeyHold(hint: Bool) {
    guard let hold = keyHold else { return }
    hold.task.cancel()
    keyHold = nil
    ui.keyHoldCardID = nil
    withAnimation(.easeOut(duration: 0.15)) { ui.holdProgress[hold.cardID] = nil }
    guard hint else { return }
    // A tap on a risky request: the button says "Press and hold" for a moment (no motion: it is
    // a keyboard action).
    ui.holdHintCardID = hold.cardID
    holdHintTask?.cancel()
    holdHintTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(1.6))
      guard !Task.isCancelled else { return }
      self?.ui.holdHintCardID = nil
    }
  }

  private func registerShortcuts() {
    for role in HotKeyRole.registrationOrder { hotKeys?.register(role, settings.shortcut(role)) }
    for role in HotKeyRole.allCases { latches[role]?.reset() }
    optionKeysOn = false
    syncOptionKeys()
    updateKeyHints()
  }

  private func updateKeyHints() {
    let allow = hotKeys?.isRegistered(.allow) == true ? settings.shortcut(.allow).display : nil
    let deny = hotKeys?.isRegistered(.deny) == true ? settings.shortcut(.deny).display : nil
    if ui.allowKey != allow { ui.allowKey = allow }
    if ui.denyKey != deny { ui.denyKey = deny }
    var hint: String?
    if !settings.shortcutHintSeen, let allow, let deny {
      hint = loc("\(allow) allow · \(deny) deny")
    }
    if ui.shortcutHint != hint { ui.shortcutHint = hint }
  }

  /// Settings recorder: validates and registers `combo` for `role`. Returns a localized error
  /// (the previous shortcut stays) or nil.
  private func setShortcut(_ role: HotKeyRole, _ combo: KeyCombo) -> String? {
    if let other = HotKeyRole.configurable.first(where: {
      $0 != role && settings.shortcut($0) == combo
    }) {
      return loc("This shortcut is already used for “\(other.title)”.")
    }
    if let error = combo.error(for: role) { return error }
    if combo.isSystemShortcut {
      return loc("macOS uses this shortcut; choose another one.")
    }
    let old = settings.shortcut(role)
    let status = hotKeys?.register(role, combo) ?? OSStatus(eventNotHandledErr)
    guard status == noErr else {
      if shortcutPauses <= 1 { hotKeys?.register(role, old) }
      updateKeyHints()
      return status == OSStatus(eventHotKeyExistsErr)
        ? loc("This shortcut is already in use; the previous one stays.")
        : loc("Could not set this shortcut (error \(String(status))); the previous one stays.")
    }
    settings.setShortcut(role, combo)
    // Registered only to test it: another recorder still listens, so it stays off for now.
    if shortcutPauses > 1 { hotKeys?.unregister(role) }
    updateKeyHints()
    return nil
  }

  /// Settings preset: every role gets its default key with the preset's modifiers, through
  /// the recorder's checks. A role that clashes only with another role's old key is tried again
  /// once the others moved. Returns the roles that kept their shortcut, with the reason.
  private func applyPreset(_ preset: ShortcutPreset) -> [HotKeyRole: String] {
    var errors: [HotKeyRole: String] = [:]
    for role in HotKeyRole.configurable {
      errors[role] = setShortcut(role, KeyCombo.presetCombo(role, preset))
    }
    for role in HotKeyRole.configurable where errors[role] != nil {
      errors[role] = setShortcut(role, KeyCombo.presetCombo(role, preset))
    }
    // A recorder still listens: the keys registered above to test them stay off until it stops.
    if shortcutPauses > 0 {
      hotKeys?.unregisterAll()
      updateKeyHints()
    }
    log("preset \(preset.rawValue) errors=\(errors.keys.map { "\($0)" }.sorted())")
    return errors
  }

  private func resetShortcuts() {
    settings.resetShortcuts()
    if shortcutPauses == 0 { registerShortcuts() } else { updateKeyHints() }
  }

  /// While a recorder listens, our own hot keys must not swallow the chord.
  /// Counted: two recorders may overlap for a moment, and the keys come back only when the
  /// last one stops listening.
  private func pauseShortcuts(_ paused: Bool) {
    if paused {
      shortcutPauses += 1
      cancelKeyHold(hint: false)
      hotKeys?.unregisterAll()
      for role in HotKeyRole.allCases { latches[role]?.reset() }
    } else {
      shortcutPauses = max(0, shortcutPauses - 1)
      if shortcutPauses == 0 { registerShortcuts() }
    }
  }

  private func panelResignedKey() {
    log("resignKey keyMode=\(ui.keyMode)")
    // collapse() clears keyMode before restoreFocus() orders the panel out, so this guard
    // keeps previousApp for that re-activation.
    guard ui.keyMode else { return }
    ui.keyMode = false
    // The user went elsewhere: never re-activate the app from the hotkey press later.
    previousApp = nil
    // The chooser closes with the keyboard gone (a click elsewhere), starting nothing.
    if ui.pomoChooser {
      collapse()
      return
    }
    updatePointer()
  }

  /// Gives the keyboard back: ordering the key panel out makes the window server pick the
  /// active app's window again; then the panel comes back without key status.
  private func restoreFocus() {
    for s in surfaces.values where s.panel.isKeyWindow {
      s.panel.orderOut(nil)
      s.panel.orderFrontRegardless()
    }
    if let app = previousApp, NSWorkspace.shared.frontmostApplication != app {
      app.activate()
    }
    previousApp = nil
  }

  /// Keyboard model while the panel is key. Returns true when the key was consumed.
  func handleKey(_ event: NSEvent) -> Bool {
    guard ui.keyMode, expandedID != nil,
      surfaces.values.contains(where: { $0.panel.isKeyWindow })
    else { return false }
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    if event.type == .flagsChanged {
      keyGate.modifiersChanged(command: flags.contains(.command))
      return false
    }
    if event.type == .keyUp {
      if keyGate.latchedKey != nil { log("keyUp \(event.keyCode)") }
      keyGate.keyUp(keyCode: event.keyCode)
      return true
    }
    return press(keyCode: event.keyCode, command: flags.contains(.command),
      shift: flags.contains(.shift), isRepeat: event.isARepeat)
  }

  /// One key-down through the gate: auto-repeat of Return / Delete / Space is dropped and a
  /// decision key decides once per press (holding ⌘⏎ approves one card, not the queue).
  @discardableResult
  private func press(keyCode: UInt16, command: Bool, shift: Bool, isRepeat: Bool) -> Bool {
    guard keyGate.keyDown(keyCode: keyCode, command: command, isRepeat: isRepeat) else {
      return true
    }
    return perform(keyCode: keyCode, command: command, shift: shift)
  }

  @discardableResult
  private func perform(keyCode: UInt16, command: Bool, shift: Bool) -> Bool {
    if ui.pomoChooser {
      if !command { chooserKey(keyCode) }
      return true
    }
    // Quick settings cover the list: only Esc (close) acts; ⏎, ⌘⏎, the arrows... would drive
    // cards and rows nobody can see.
    if ui.quickSettings {
      guard keyCode == 53 else { return false }
      collapse()
      return true
    }
    switch keyCode {
    case 36, 76:  // return / enter
      if command && shift {
        decideAlwaysSelected()
      } else if command {
        decideSelected(.allow)
      } else if let sid = ui.selectedSessionID ?? selectedCard?.sessionID {
        Task { _ = await self.focus(sessionID: sid) }
      }
    case 51, 117:  // delete / forward delete
      if command { decideSelected(.deny(message: PermissionDecision.defaultDenyMessage)) }
    case 123: pager(-1)
    case 124: pager(1)
    case 125: moveSession(1)
    case 126: moveSession(-1)
    case 53: collapse()
    case 49:  // space: show the full request, then page through it (or the rule), then close it
      if let id = selectedCard?.id {
        if ui.openedCards.contains(id), !ui.readToEnd.contains(id) {
          ui.detailPage[id, default: 0] += 1
        } else if ui.moreCardID == id, !ui.ruleRead.contains(id) {
          ui.rulePage[id, default: 0] += 1
        } else {
          toggleDetail(id)
        }
      }
    default:
      break
    }
    return true
  }

  private var selectedCard: PendingPermission? {
    ui.selectedCardID.flatMap { store.card(id: $0) } ?? store.pending.first
  }

  private func decideSelected(_ decision: PermissionDecision) {
    guard let card = selectedCard else { return }
    decide(card.id, decision, source: .key)
  }

  /// ⌘⇧⏎: the first press opens the ⋯ section showing the rule; only a press while the rule
  /// is on screen adds it.
  private func decideAlwaysSelected() {
    guard let card = selectedCard else { return }
    decide(card.id, .always, source: .key)
  }

  private func visibleOrder() -> [Session] {
    let live = store.panelOrder
    guard let frozen = ui.frozenOrder else { return live }
    return SessionStore.applyFrozen(frozen, to: live)
  }

  private func moveSession(_ delta: Int) {
    let list = visibleOrder()
    guard !list.isEmpty else { return }
    let idx = list.firstIndex { $0.id == ui.selectedSessionID } ?? (delta > 0 ? -1 : list.count)
    let next = min(max(idx + delta, 0), list.count - 1)
    let s = list[next]
    ui.selectedSessionID = s.id
    // A session with a card moves into the card slot; the list scrolls to any other one
    // (ExpandedBody follows selectedSessionID with its ScrollViewReader).
    if let card = store.firstCard(for: s.id) { selectCard(card.id) }
  }

  // MARK: - Decisions (the single path for clicks, holds, keys and global shortcuts)

  func decide(_ id: String, _ decision: PermissionDecision, source: DecisionSource) {
    // The chooser or Quick settings cover the cards: nothing hidden behind them is decided
    // (e.g. a hold-to-allow that started on the panel before ⌃⌥P turned it into the chooser).
    guard !panelCovered, let card = store.card(id: id) else { return }
    let now = Date()
    guard store.isArmed(card), now >= ui.pagerArmedAt else { return }
    if source == .key {
      // Keys act only on the card in the panel's slot, i.e. the one on screen.
      guard now >= ui.keysArmedAt, ui.keyMode, expandedID != nil,
        RowKind.slotCard(store: store, ui: ui)?.id == card.id
      else { return }
    }
    if source.isGlobal {
      // Global shortcuts: only the request on screen (the wings' text or the panel's card),
      // never "Always".
      guard decision != .always, now >= ui.keysArmedAt,
        shownRequest(at: now)?.cardID == card.id
      else { return }
    }
    let inWings = source.isGlobal && expandedID == nil
    if case .deny = decision {
      finish(card, decision, source: source)
      return
    }
    // The wing shows one short line: a shortcut may allow only when that line is the whole
    // request; otherwise the panel opens on it.
    if inWings && !wingShowsWhole(card) {
      if let peekID = peekSurfaceID {
        ui.selectedCardID = id
        expand(peekID, reason: .click)
      }
      return
    }
    // A long request is allowed only after its whole text was on screen, down to the end.
    if card.needsExpansion && !(ui.openedCards.contains(id) && ui.readToEnd.contains(id)) {
      return
    }
    // "Always" adds a permanent rule: only once that rule has been on screen a moment
    // (⌘⇧⏎ first opens it; a later, separate press saves it).
    if decision == .always && ui.moreCardID != card.id {
      if source == .key {
        withAnimation(.easeOut(duration: 0.16)) { setMore(card.id) }
        ui.pagerArmedAt = now.addingTimeInterval(0.35)
        scheduleArmTick()
      }
      return
    }
    if decision == .always && now < ui.moreArmedAt {
      return
    }
    // ... and only once that whole rule has been on screen, down to its end (a long rule
    // scrolls). No rule shown means no "Always".
    if decision == .always && (card.alwaysDescription == nil || !ui.ruleRead.contains(id)) {
      return
    }
    if card.risk != nil, source != .key, !source.isHold {
      return
    }
    finish(card, decision, source: source)
  }

  /// "Deny all N requests in this session": every card of the session, in one step.
  private func denyAll(sessionID: String) {
    guard !panelCovered else { return }
    let cards = store.cards(for: sessionID)
    guard let first = cards.first, store.isArmed(first), Date() >= ui.pagerArmedAt else { return }
    let selectedGoes = cards.contains { $0.id == ui.selectedCardID }
    store.denyAll(sessionID: sessionID)
    if let shown = wings.current?.cardID, cards.contains(where: { $0.id == shown }) {
      wings.clear()
    }
    if selectedGoes {
      ui.selectedCardID = store.pending.first?.id
      if ui.keyMode, let next = store.pending.first { ui.selectedSessionID = next.sessionID }
    }
    ui.moreCardID = nil
    refresh()
  }

  private func finish(
    _ card: PendingPermission, _ decision: PermissionDecision, source: DecisionSource
  ) {
    let index = store.queuePosition(of: card.id)?.index ?? 0
    let wasSelected = ui.selectedCardID == nil || ui.selectedCardID == card.id
    let inWings = source.isGlobal && expandedID == nil
    let shortcutPanel = ui.shortcutOpen && source.isGlobal
    if keyHold?.cardID == card.id { cancelKeyHold(hint: false) }
    store.decide(id: card.id, decision: decision)
    // The next card slides into the slot: keys wait as long as clicks do.
    ui.keysArmedAt = max(ui.keysArmedAt, Date().addingTimeInterval(store.removalArmDelay))
    if wings.current?.cardID == card.id { wings.clear() }
    if wasSelected, !store.pending.isEmpty {
      let next = store.pending[min(index, store.pending.count - 1)]
      ui.selectedCardID = next.id
      if ui.keyMode { ui.selectedSessionID = next.sessionID }
    }
    ui.moreCardID = nil
    // A panel a shortcut opened for this request closes with it.
    if shortcutPanel { collapse() }
    refresh()
    if inWings || shortcutPanel { scheduleNextPeek() }
  }

  /// After a shortcut decision with the panel closed (or in a panel a shortcut opened), the
  /// oldest pending request shows in the wings a moment later, never under the same key press.
  private func scheduleNextPeek() {
    nextPeekTask?.cancel()
    guard !store.pending.isEmpty else { return }
    nextPeekTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(Self.nextPeekDelay))
      guard !Task.isCancelled, let self else { return }
      self.nextPeekTask = nil
      // A request whose terminal is in front (and the option on) stays in the panel.
      guard self.expandedID == nil, self.wings.current?.kind != .permission,
        let next = self.store.pending.first(where: {
          self.islandShows("permission", for: $0.sessionID)
        })
      else { return }
      self.showPeek(next)
    }
  }

  /// Shows the text of `card` in the wings again (4 s); the shortcuts wait the new card delay
  /// (the request under the user just changed).
  private func showPeek(_ card: PendingPermission) {
    wings.show(cardID: card.id, sessionID: card.sessionID, at: Date())
    ui.pagerArmedAt = max(ui.pagerArmedAt, Date().addingTimeInterval(SessionStore.armDelayNew))
    refresh()
  }

  private func pager(_ delta: Int) {
    let cards = store.pending
    guard cards.count > 1 else { return }
    let idx = cards.firstIndex { $0.id == selectedCard?.id } ?? 0
    let next = cards[((idx + delta) % cards.count + cards.count) % cards.count]
    selectCard(next.id)
    ui.selectedSessionID = next.sessionID
  }

  private func selectCard(_ id: String) {
    guard ui.selectedCardID != id else { return }
    ui.selectedCardID = id
    ui.moreCardID = nil
    // Same delay as a new card: the card under the pointer just changed.
    ui.pagerArmedAt = Date().addingTimeInterval(SessionStore.armDelayNew)
    syncSlotOrder()
    scheduleArmTick()
  }

  private func toggleDetail(_ id: String) {
    if ui.openedCards.contains(id) {
      ui.openedCards.remove(id)
    } else {
      ui.openedCards.insert(id)
    }
  }

  // MARK: - Shelf to session

  /// The dragged shelf item goes on the clipboard and the session's tab comes forward, so
  /// ⌃V (Claude Code) or ⌘V pastes it there.
  private func dropShelf(on sessionID: String) -> Bool {
    defer { modules.shelf.draggingID = nil }
    guard let id = modules.shelf.draggingID, let item = modules.shelf.item(id: id) else {
      return false
    }
    modules.shelf.copy(item)
    Task { @MainActor in _ = await focus(sessionID: sessionID) }
    return true
  }

  // MARK: - Questions

  /// Held questions: each new one shows in the wings once, even when its "question" event
  /// already went by; its mark then lingers until it is answered (Focus off).
  private var shownQuestions: Set<String> = []

  /// A debug route presses a global key: whatever it opens must not take the keyboard.
  private var debugKeyless = false

  /// ⌃⌥1…4 are registered only while a question's options are on screen (the open panel).
  private var optionKeysOn = false

  /// The held question whose options the user sees right now: the oldest, while the panel is
  /// open. The wings show no options (a click on them opens the panel).
  private func shownQuestion() -> PendingQuestion? {
    expandedID != nil && !panelCovered ? store.questions.first : nil
  }

  private func syncOptionKeys() {
    let want = shownQuestion() != nil
    guard want != optionKeysOn else { return }
    optionKeysOn = want
    for role in HotKeyRole.allCases where role.optionIndex != nil {
      if want { hotKeys?.register(role, KeyCombo.defaultCombo(role)) } else {
        hotKeys?.unregister(role)
      }
    }
  }

  private func questionArmed(_ id: String) -> Bool {
    Date() >= (ui.questionArmedAt[id] ?? .distantFuture)
  }

  private func pickOption(_ id: String, _ option: Int) {
    guard questionArmed(id), let q = store.questions.first(where: { $0.id == id }) else { return }
    let index = min(ui.questionIndex[id] ?? 0, q.questions.count - 1)
    let asked = q.questions[index]
    guard option < asked.options.count else { return }
    let label = asked.options[option].label
    var picks = ui.questionPicks[id] ?? [:]
    var list = picks[asked.question] ?? []
    if asked.multiSelect {
      if list.contains(label) { list.removeAll { $0 == label } } else { list.append(label) }
    } else {
      list = [label]
    }
    picks[asked.question] = list
    ui.questionPicks[id] = picks
  }

  /// Next question, or send when on the last one with every question answered.
  private func questionNext(_ id: String) {
    guard questionArmed(id), let q = store.questions.first(where: { $0.id == id }) else { return }
    let index = min(ui.questionIndex[id] ?? 0, q.questions.count - 1)
    let picks = ui.questionPicks[id] ?? [:]
    guard !(picks[q.questions[index].question] ?? []).isEmpty else { return }
    if index < q.questions.count - 1 {
      ui.questionIndex[id] = index + 1
    } else {
      answerQuestion(id, picks)
    }
  }

  private func syncQuestionPeek() {
    let ids = Set(store.questions.map(\.id))
    shownQuestions.formIntersection(ids)
    for q in store.questions where ui.questionArmedAt[q.id] == nil {
      ui.questionArmedAt[q.id] = Date().addingTimeInterval(QuestionAnswerView.armDelay)
    }
    for key in Array(ui.questionArmedAt.keys) where !ids.contains(key) {
      ui.questionArmedAt[key] = nil
      ui.questionPicks[key] = nil
      ui.questionIndex[key] = nil
    }
    guard expandedID == nil else { return }
    // In Meeting a question is only counted as shown: its open mark comes back after the
    // meeting, but not its 4 s text (`AlertMode.showsWings`).
    for q in store.questions where !shownQuestions.contains(q.id) {
      shownQuestions.insert(q.id)
      if settings.mode.showsWings {
        wings.receive(attention: "question", sessionID: q.sessionID, at: Date())
      }
    }
  }

  private func answerQuestion(_ id: String, _ answers: [String: [String]]) {
    guard let q = store.questions.first(where: { $0.id == id }) else { return }
    guard store.answerQuestion(id: id, answers: answers) else { return }
    if wings.current?.sessionIDs.first == q.sessionID, wings.current?.kind == .attention {
      wings.clear()
    }
    refresh()
  }

  private func releaseQuestion(_ id: String) {
    guard let q = store.questions.first(where: { $0.id == id }) else { return }
    store.releaseQuestion(id: id)
    if wings.current?.sessionIDs.first == q.sessionID { wings.clear() }
    Task { @MainActor in _ = await focus(sessionID: q.sessionID) }
    refresh()
  }

  // MARK: - Effects

  /// A module note: shown unless the panel is open (its tiles show the same), never over a
  /// Claude item in the wings (the planner queues it), only in Normal (`AlertMode`).
  private func moduleNote(_ note: ModuleNote) {
    debugNotesFired[note.source.rawValue, default: 0] += 1
    guard expandedID == nil, settings.mode.showsModuleNotes else { return }
    if wings.receive(module: note, at: Date()) { refresh() }
  }

  private func handle(_ effect: StoreEffect) {
    if case .bell(let sessionID, let type) = effect {
      ringBell(for: sessionID, notificationType: type)
      return
    }
    guard case .attention(let sessionID, let kind) = effect else {
      // Sounds and expansion are driven by the attention kind (no auto-expand).
      return
    }
    if kind == "quiet" {
      // Working but silent for 10 min: a module-level note (never over a Claude peek).
      let name = store.sessions[sessionID].map { store.displayName(for: $0) } ?? loc("Session")
      moduleNote(
        ModuleNote(
          source: .claude, id: "quiet:\(sessionID):\(Int(Date().timeIntervalSince1970))",
          title: loc("\(name) has been quiet for 10 min"),
          subtitle: loc("A long command is running, or it may be stuck"), digits: "10", unit: loc("min"),
          validUntil: Date().addingTimeInterval(600)))
      return
    }
    onAttention?(sessionID, kind)
    // Quiet lets only what blocks Claude through, silently; Meeting lets nothing through
    // (`AlertMode`). Everything still waits in the panel.
    let mode = settings.mode
    guard mode.shows(kind: kind) else { return }
    if mode.playsSounds, let e = SoundEvent(attention: kind), settings.soundEnabled(e) {
      settings.play(settings.soundName(e))
    }
    guard expandedID == nil, islandShows(kind, for: sessionID) else { return }
    let cardID = kind == "permission"
      ? store.pending.last(where: { $0.sessionID == sessionID })?.id : nil
    if wings.receive(attention: kind, sessionID: sessionID, cardID: cardID, at: Date()) {
      refresh()
    }
  }

  /// Whether the island of attention `kind` for `sessionID` may be on screen while `front` (by
  /// default the current front app) is in front: hidden while the session's terminal is (see
  /// `TerminalIslands`), and when the mode hides its kind (`AlertMode.shows`: in Quiet a done
  /// or an error, in Meeting everything).
  private func islandShows(
    _ kind: String, for sessionID: String,
    front: String? = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
  ) -> Bool {
    guard settings.mode.shows(kind: kind) else { return false }
    let session = store.sessions[sessionID]
    return TerminalIslands.shows(
      kind: kind, hideWhileTerminalInFront: settings.hideIslandsWhileTerminalInFront,
      questionMode: settings.questionMode, termProgram: session?.termProgram,
      terminalBundleID: session?.hostBundleID, frontmostBundleID: front)
  }

  /// Darwin notification token of `observeFocus` (kept for the app's lifetime).
  private var focusToken: Int32 = 0
  /// Follows macOS's own Focus state (see `SystemFocus`).
  private var systemFocusWatcher: SystemFocusWatcher?

  /// Focus, two ways (see `FocusIslands`): macOS's own Do Not Disturb store, watched for
  /// changes, and the backup value a Shortcuts automation writes (read again when it posts its
  /// notification). The settings observer then takes away what a Focus hides. Demo instances
  /// keep their own.
  private func observeFocus() {
    guard !NotchSettings.isDemo else { return }
    notify_register_dispatch(FocusIslands.notifyName, &focusToken, .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.settings.reloadFocusActive() }
    }
    let watcher = SystemFocusWatcher { [weak self] state in
      guard let self else { return }
      self.log("system focus \(state.rawValue)")
      self.settings.systemFocus = state
    }
    systemFocusWatcher = watcher
    watcher.start()
  }

  /// Follows Detect calls (`CallWatcher`): watching while the setting is on. Demo instances
  /// never watch: their values come from `/debug/ui` ("calls").
  private var callWatcher: CallWatcher?

  private func observeCalls() {
    guard !NotchSettings.isDemo else { return }
    withObservationTracking {
      _ = settings.detectCalls
    } onChange: { [weak self] in
      Task { @MainActor in self?.observeCalls() }
    }
    guard settings.detectCalls else {
      callWatcher?.stop()
      return
    }
    if callWatcher == nil {
      callWatcher = CallWatcher { [weak self] hold in
        guard let self else { return }
        self.log(
          "calls microphone=\(hold.microphone) camera=\(hold.camera) "
            + "ending=\(hold.microphoneEnding)/\(hold.cameraEnding)")
        self.settings.micInUse = hold.microphone
        self.settings.cameraInUse = hold.camera
        self.settings.micEnding = hold.microphoneEnding
        self.settings.cameraEnding = hold.cameraEnding
      }
    }
    callWatcher?.start()
  }

  /// Optional: a Claude Code notification rings the session's terminal bell (see
  /// `TerminalBell`); in Quiet and Meeting only one that needs an answer. Demo sessions never ring:
  /// their ttys are made up or someone else's. The session's claude process must still own the
  /// tty, so a terminal reused by another program is never rung.
  private func ringBell(for sessionID: String, notificationType: String?) {
    guard settings.terminalBell, !NotchSettings.isDemo,
      TerminalBell.ringsNow(notificationType: notificationType, mode: settings.mode),
      let session = store.sessions[sessionID], let tty = session.terminal, store.isAlive(session)
    else { return }
    TerminalBell.ring(tty: tty)
  }

  /// An app came to the front (or the mode changed): the Claude item in the wings goes if it is
  /// hidden now, e.g. its session's terminal is that app (see `TerminalIslands`; a Focus ends
  /// a done / error / module item in `WingPlanner.setFocusActive`), so switching to the
  /// terminal clears what it already shows. A lingering mark is only hidden
  /// while that terminal is in front (`markShows`): it shows again when the user leaves it,
  /// until what it stands for is handled. The long text never comes back by itself.
  private func dropHiddenIsland(
    front: String? = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
  ) {
    if let cur = wings.current, let sid = cur.sessionIDs.first,
      let kind = TerminalIslands.kind(
        of: cur, statusKind: store.sessions[sid]?.status.kind,
        heldInNotch: store.question(for: sid) != nil),
      !islandShows(kind, for: sid, front: front)
    {
      wings.clear()
    }
    // A mark hidden while its terminal was in front shows again once another app is.
    guard ui.wings != nil || !wings.marks.isEmpty else { return }
    refresh()
  }

  private func trackStore() {
    withObservationTracking {
      _ = store.pending.count
      _ = store.questions.count
      _ = store.attentionCount
      _ = store.workingCount
      _ = store.activeWorkingCount
      _ = store.doneUnseenCount
      _ = store.sessions.count
    } onChange: { [weak self] in
      Task { @MainActor in
        self?.refresh()
        self?.trackStore()
      }
    }
  }

  private func trackSettings() {
    withObservationTracking {
      _ = settings.displayMode
    } onChange: { [weak self] in
      Task { @MainActor in
        self?.rebuildSurfaces()
        self?.refresh()
        self?.trackSettings()
      }
    }
  }

  private func trackPeekSettings() {
    withObservationTracking {
      _ = settings.shortcutHintSeen
      _ = settings.answerQuestionsInNotch
      _ = settings.mode
      _ = settings.wingsMarkOnly
      _ = settings.hideIslandsWhileTerminalInFront
    } onChange: { [weak self] in
      Task { @MainActor in
        guard let self else { return }
        self.wings.markOnly = self.settings.wingsMarkOnly
        self.wings.setFocusActive(self.settings.mode.marksOnly)
        self.dropHiddenIsland()
        self.applyQuestionMode()
        self.refresh()
        self.updateKeyHints()
        self.trackPeekSettings()
      }
    }
  }

  /// The question setting changed. Switched to terminal-only: every held question goes back
  /// to its terminal at once (and its answer peek with it).
  private func applyQuestionMode() {
    let mode = settings.questionMode
    guard wings.questionMode != mode else { return }
    wings.questionMode = mode
    guard mode == .terminalOnly, !store.questions.isEmpty else { return }
    if let cur = wings.current, cur.kind == .attention, let sid = cur.sessionIDs.first,
      store.question(for: sid) != nil
    {
      wings.clear()
    }
    store.releaseAllQuestions()
    refresh()
  }

  // MARK: - Actions

  private func makeActions() -> NotchActions {
    NotchActions(
      decide: { [weak self] id, decision, source in self?.decide(id, decision, source: source) },
      toggleDetail: { [weak self] id in self?.toggleDetail(id) },
      readToEnd: { [weak self] id, trigger in
        guard let self, !self.ui.readToEnd.contains(id) else { return }
        self.ui.readToEnd.insert(id)
        // The page that reveals the end is on screen a moment before the same key (or a
        // click) may allow: paging and allowing are never one tap rhythm.
        self.ui.pagerArmedAt = max(
          self.ui.pagerArmedAt, Date().addingTimeInterval(SessionStore.armDelayNew))
        self.scheduleArmTick()
        self.ui.readTrigger["text:\(id)"] = trigger
        self.log("read_to_end \(id) \(trigger)")
      },
      ruleRead: { [weak self] id, trigger in
        guard let self, !self.ui.ruleRead.contains(id) else { return }
        self.ui.ruleRead.insert(id)
        self.ui.readTrigger["rule:\(id)"] = trigger
        self.log("rule_read \(id) \(trigger)")
      },
      toggleMore: { [weak self] id in
        guard let self else { return }
        withAnimation(.easeOut(duration: 0.16)) {
          self.setMore(self.ui.moreCardID == id ? nil : id)
        }
      },
      pager: { [weak self] delta in self?.pager(delta) },
      selectCard: { [weak self] id in
        self?.selectCard(id)
        self?.ui.selectedSessionID = self?.store.card(id: id)?.sessionID
      },
      focus: { [weak self] sid in
        guard let self, self.rowClicksArmed() else { return }
        Task { @MainActor in _ = await self.focus(sessionID: sid) }
      },
      markSeen: { [weak self] sid in self?.store.markSeen(sessionID: sid) },
      hide: { [weak self] sid in
        guard let self, self.rowClicksArmed() else { return }
        clickLog.notice("hide \(String(sid.prefix(8)), privacy: .public)")
        withAnimation(Motion.reduce ? nil : Motion.rowHide) {
          if self.store.hide(sessionID: sid) { self.disarmRowClicks() }
        }
      },
      unhide: { [weak self] sid in
        guard let self, self.rowClicksArmed() else { return }
        withAnimation(Motion.reduce ? nil : Motion.rowHide) {
          self.store.unhide(sessionID: sid)
          self.refreezeShownOrder()
        }
        self.disarmRowClicks()
      },
      togglePinChat: { [weak self] sid in
        guard let self, self.rowClicksArmed() else { return }
        clickLog.notice("pin \(String(sid.prefix(8)), privacy: .public)")
        withAnimation(Motion.reduce ? nil : Motion.rowShift) {
          self.store.togglePin(sessionID: sid)
          self.refreezeShownOrder()
        }
        self.disarmRowClicks()
      },
      reorderChats: { [weak self] group in
        guard let self else { return }
        self.store.reorder(group: group)
        self.refreezeShownOrder()
      },
      rowDrag: { [weak self] sid in
        guard let self else { return }
        self.ui.draggingRowID = sid
        if sid == nil {
          // The tap that may follow the drag's mouse-up must not jump to the terminal.
          self.disarmRowClicks()
          // The pointer may have left the panel during the drag: it closes now.
          self.updatePointer()
        }
      },
      unhideAll: { [weak self] in
        guard let self, self.rowClicksArmed() else { return }
        withAnimation(Motion.reduce ? nil : Motion.rowHide) {
          self.store.unhideAll()
          self.refreezeShownOrder()
        }
        self.disarmRowClicks()
      },
      markAllSeen: { [weak self] in
        guard let self else { return }
        for s in self.store.sessions.values where s.unseen { self.store.markSeen(sessionID: s.id) }
      },
      denyAll: { [weak self] sid in self?.denyAll(sessionID: sid) },
      togglePin: { [weak self] in self?.ui.pinned.toggle() },
      openSettings: { [weak self] in self?.openSettings() },
      toggleQuickSettings: { [weak self] in self?.toggleQuickSettings() },
      expand: { [weak self] id in self?.expand(id, reason: .click) },
      wingTap: { [weak self] id in self?.wingTap(id) },
      showCards: { [weak self] in
        guard let self, let first = self.store.pending.first else { return }
        // The chip stays in the band over Quick settings: it brings the list back first.
        self.leaveQuickSettings()
        self.selectCard(first.id)
        self.ui.selectedSessionID = first.sessionID
        self.ui.slotFrozenEmpty = false
        self.refresh()
      },
      bodyHeight: { [weak self] id, mode, h in
        guard let s = self?.surfaces[id], abs((s.state.bodyHeight[mode] ?? 0) - h) > 0.5 else {
          return
        }
        // A content change inside an open shape re-targets the same spring from where the
        // shape is now (no jump while it is still opening).
        withAnimation(Motion.reduce ? Motion.crossfade : Motion.resize) {
          s.state.bodyHeight[mode] = h
        }
      },
      chooserHeight: { [weak self] id, h in
        guard let s = self?.surfaces[id], abs(s.state.chooserHeight - h) > 0.5 else { return }
        withAnimation(Motion.reduce ? Motion.crossfade : Motion.resize) {
          s.state.chooserHeight = h
        }
      },
      ghosttyConsent: { [weak self] in self?.ghosttyConsent(dryRun: false) },
      answerQuestion: { [weak self] id, answers in self?.answerQuestion(id, answers) },
      releaseQuestion: { [weak self] id in self?.releaseQuestion(id) },
      pickOption: { [weak self] id, i in self?.pickOption(id, i) },
      pickPomodoro: { [weak self] layout in self?.pickPomodoro(layout) },
      questionNext: { [weak self] id in self?.questionNext(id) },
      questionBack: { [weak self] id in
        guard let self, let i = self.ui.questionIndex[id], i > 0 else { return }
        self.ui.questionIndex[id] = i - 1
      },
      dropShelf: { [weak self] sid in self?.dropShelf(on: sid) ?? false }
    )
  }

  /// The Settings window ("All settings…" on the quick page, the menu-bar item, Spotlight). An
  /// open panel closes first: the window is where the user works now.
  func openSettings() {
    if expandedID != nil {
      // The window takes the keyboard next: re-activating the app the panel came from first
      // could put the window behind it.
      previousApp = nil
      collapse()
    }
    settingsWindow?.show()
  }

  /// ⚙ in the panel band: the open panel turns into Quick settings, or back into the list.
  private func toggleQuickSettings() {
    guard expandedID != nil else { return }
    if ui.quickSettings {
      leaveQuickSettings()
    } else {
      quickSettingsSeen = waitingIDs()
      ui.quickSettings = true
    }
    refresh()
  }

  /// The chooser or Quick settings cover the open panel's cards and rows: nothing behind them
  /// may be decided or driven by keys.
  private var panelCovered: Bool { expandedID != nil && (ui.pomoChooser || ui.quickSettings) }

  /// Requests and questions waiting when Quick settings opened: one that arrives later brings
  /// the list back (`refresh`), so nothing waits unseen behind the page.
  private var quickSettingsSeen: Set<String> = []

  private func waitingIDs() -> Set<String> {
    Set(store.pending.map(\.id) + store.questions.map(\.id))
  }

  /// Back to the list from Quick settings. The cards come on screen again, so they wait the
  /// new-card delay before a key or a button decides them, like a card that just arrived.
  private func leaveQuickSettings() {
    guard ui.quickSettings else { return }
    ui.quickSettings = false
    let now = Date()
    ui.pagerArmedAt = max(ui.pagerArmedAt, now.addingTimeInterval(SessionStore.armDelayNew))
    // The rows come back under a still pointer: the second click of a double-click on
    // "‹ Back" must not land on one (focus, hide, pin).
    disarmRowClicks()
    if let q = store.questions.first {
      ui.questionArmedAt[q.id] = max(
        ui.questionArmedAt[q.id] ?? .distantPast, now.addingTimeInterval(QuestionAnswerView.armDelay))
    }
    scheduleArmTick()
  }

  /// Whether a click on a row may act now (see `rowClicksArmedAt`); a dropped one is logged.
  /// A row drag lasts only while the mouse button is down: one still marked after the button
  /// came up lost its end (its row left the list mid-drag, so the gesture never ended). It is
  /// cleared, or the panel would stay open and drop every row click.
  private func clearStaleRowDrag() {
    guard ui.draggingRowID != nil, NSEvent.pressedMouseButtons & 1 == 0 else { return }
    clickLog.notice("row drag cleared: the button is up")
    ui.draggingRowID = nil
  }

  private func rowClicksArmed() -> Bool {
    clearStaleRowDrag()
    // The press that ends a drag is no click on the row.
    guard ui.draggingRowID == nil else {
      clickLog.notice("row click dropped: a row is being dragged")
      return false
    }
    guard Date() >= rowClicksArmedAt else {
      clickLog.notice("row click dropped: the rows just moved")
      return false
    }
    return true
  }

  /// A chat shown again while the list is frozen goes back to its tab position, not to the
  /// end of the frozen list (`applyFrozen` puts unknown ids last, maybe under the fade).
  private func refreezeShownOrder() {
    guard ui.frozenOrder != nil else { return }
    ui.frozenOrder = store.panelOrder.map(\.id)
  }

  private func disarmRowClicks() {
    rowClicksArmedAt = Date().addingTimeInterval(store.removalArmDelay)
  }

  /// Jumps to the session's terminal, clears its unseen state, shows a hint on failure.
  func focus(sessionID: String) async -> FocusOutcome {
    guard let session = store.sessions[sessionID] else { return .failed }
    if !store.isAlive(session) { store.sweep() }
    let wasKey = ui.keyMode
    let outcome = await Terminals.focus(session, probe: store.probe)
    if outcome.reachedSession {
      store.markSeen(sessionID: sessionID)
      // The terminal is now frontmost on purpose: collapsing must not re-activate the app
      // that was frontmost when the hotkey was pressed.
      previousApp = nil
      // The open panel covers the top of the screen, the terminal's tab bar included: left
      // open, the tab changed behind it and the click looked dead. It closes once the chat is
      // reached, so its tab is in sight (a pinned panel stays; a missed jump keeps the panel
      // open for its hint).
      if wasKey || ui.keyMode || (expandedID != nil && !ui.pinned) { collapse() }
    }
    showHint(outcome.hint(chat: store.chatLabel(for: session)))
    return outcome
  }

  private func showHint(_ text: String?, seconds: Double = 8) {
    hintTask?.cancel()
    ui.focusHint = text
    guard text != nil else { return }
    hintTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(seconds))
      guard !Task.isCancelled else { return }
      self?.ui.focusHint = nil
    }
  }

  // MARK: - Ghostty Automation consent

  enum ConsentAction: String {
    /// macOS has not asked yet: show its prompt.
    case request
    /// The user said no: only System Settings > Privacy & Security > Automation can change it.
    case openSettings = "open_settings"
    /// Ghostty is not running (no prompt is possible without the target).
    case unavailable
    case none
  }

  /// Re-reads the Automation status without asking (never raises the prompt).
  func refreshConsent() {
    guard consentOverride == nil else { return }
    Task { [weak self] in
      let status = await Terminals.automationStatus(bundleID: Terminals.ghosttyBundleID)
      // -600: Ghostty not running, says nothing about the grant.
      guard let self, self.consentOverride == nil, status != -600 else { return }
      if self.ui.ghosttyAutomation != status { self.ui.ghosttyAutomation = status }
    }
  }

  func consentAction() -> ConsentAction {
    switch ui.ghosttyConsent {
    case .granted: return .none
    case .denied: return .openSettings
    case .notDetermined, .unknown:
      return Terminals.isRunning(Terminals.ghosttyBundleID) ? .request : .unavailable
    }
  }

  /// "Grant Ghostty permission" (band icon / menu). A dry run only reports what a click would do.
  @discardableResult
  func ghosttyConsent(dryRun: Bool) -> ConsentAction {
    let action = consentAction()
    lastConsent = (action, dryRun)
    log("consent \(action.rawValue) dry=\(dryRun)")
    guard !dryRun else { return action }
    switch action {
    case .request:
      guard !ui.consentAsking else { return action }
      ui.consentAsking = true
      Task { [weak self] in
        let status = await Terminals.requestAutomation(bundleID: Terminals.ghosttyBundleID)
        guard let self else { return }
        self.ui.consentAsking = false
        if status != -600 { self.ui.ghosttyAutomation = status }
        switch status {
        case 0: self.showHint(loc("Ghostty permission granted"), seconds: 2.5)
        case -1743:
          self.showHint(loc(
            "Ghostty permission was denied: you can turn it on in System Settings > Privacy & Security > Automation (lock icon)"))
        default: break
        }
      }
    case .openSettings:
      if let url = URL(string: GhosttyConsent.settingsURL) { NSWorkspace.shared.open(url) }
    case .unavailable:
      showHint(loc("Open Ghostty first to grant the permission"))
    case .none:
      break
    }
    return action
  }

  func showMenu(on surface: NotchSurface) {
    guard let m = menu?.buildMenu() else { return }
    let view = surface.hostingView
    let point = view.convert(surface.panel.mouseLocationOutsideOfEventStream, from: nil)
    menuOpen = true
    surface.panel.ignoresMouseEvents = false
    m.popUp(positioning: nil, at: point, in: view)
    menuOpen = false
    updatePointer()
  }

  /// A press the global monitor saw, so it went to another app: the pointer reached the notch
  /// and clicked before `updatePointer` let the panel take clicks. Only inside the notch's own
  /// band (the menu bar there, where the press did nothing else) does it still act as a notch
  /// press; below the band it may have hit the page, so it is left alone.
  private func missedPress(at p: NSPoint) {
    // A press over an open panel that went to another app: something covered the panel or it
    // was letting clicks through. The log says which (see `clickLog`).
    for s in surfaces.values where s.state.mode == .expanded {
      if s.boundingRect(hasSessions: hasSessions).contains(p) {
        clickLog.notice(
          "press at \(Int(p.x)),\(Int(p.y)) over the open panel went to another app (ignores clicks: \(s.panel.ignoresMouseEvents), front app: \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-", privacy: .public))")
      }
    }
    updatePointer()
    for s in surfaces.values where s.state.mode != .expanded && s.pointerAtAppear == nil {
      let g = s.state.geometry
      let band = NSRect(
        x: g.screenFrame.midX - g.notchWidth / 2, y: g.screenFrame.maxY - g.bandHeight,
        width: g.notchWidth, height: g.bandHeight + 1)
      guard band.contains(p) else { continue }
      _ = press(at: p, on: s)
      return
    }
  }

  /// A left press on a collapsed notch (with its status line or timer pill) opens the panel; on
  /// the wings or the notch between them it does what a wing click does. Anything else (ears,
  /// the open panel) is left to the views.
  private func press(at p: NSPoint, on s: NotchSurface) -> Bool {
    clickLog.notice(
      "press at \(Int(p.x)),\(Int(p.y)) on the panel, mode \(s.state.mode.rawValue, privacy: .public)")
    let live = hasSessions && !s.state.restsEmpty
    let g = s.state.geometry
    let pill = modules.timerPill(on: g) && !s.state.restsEmpty
    let cx = g.screenFrame.midX
    let top = g.screenFrame.maxY
    let depth = NotchMetrics.collapsedDepth(g, sessions: live, pill: pill)
    let notch = TopEdgeRect.hanging(minX: cx - g.notchWidth / 2, width: g.notchWidth, top: top, depth: depth)
    switch s.state.mode {
    case .collapsed:
      guard notch.contains(p),
        s.isLive(
          hasSessions: live, pill: pill, timerEar: modules.timerEar(on: g),
          vpnEar: vpnEarWidth(on: g, live: live))
      else { return false }
      expand(s.displayID, reason: .click)
      return true
    case .peek:
      let i = s.island
      let wings = TopEdgeRect.hanging(minX: cx - i.topWidth / 2, width: i.topWidth, top: top, depth: i.height)
      guard wings.contains(p) || notch.contains(p) else { return false }
      wingTap(s.displayID)
      return true
    case .expanded:
      return false
    }
  }

  func installRightClick() {
    for s in surfaces.values where s.hostingView.onRightClick == nil {
      s.hostingView.onRightClick = { [weak self, weak s] in
        guard let self, let s else { return }
        self.showMenu(on: s)
      }
      s.hostingView.onPointerMoved = { [weak self] in self?.updatePointer() }
      s.hostingView.onPress = { [weak self, weak s] p in
        guard let self, let s else { return false }
        return self.press(at: p, on: s)
      }
      s.hostingView.updateTrackingAreas()
    }
  }

  // MARK: - Debug

  /// `/debug/state` `ui.vpn`: the module, its phase and what the ear shows now.
  private func debugVPN() -> JSONValue {
    let vpn = modules.vpn
    let status = vpn.status
    let phase: String
    switch status.phase {
    case .off: phase = "off"
    case .connecting: phase = "connecting"
    case .connected: phase = "connected"
    case .dropped: phase = "dropped"
    case .failed: phase = "failed"
    }
    let ear: String? = VPNEar.look(status, mode: settings.mode, at: Date()).map {
      switch $0 {
      case .locked: return "locked"
      case .connecting(let looping): return looping ? "connecting" : "connecting_rest"
      case .dropped: return "dropped"
      case .alert: return "alert"
      }
    }
    let oneShot: JSONValue = vpn.oneShot.map { shot in
      let moment: String
      switch shot.moment {
      case .connecting: moment = "connecting"
      case .connected: moment = "connected"
      case .dropped: moment = "dropped"
      case .failed: moment = "failed"
      }
      return .object(["moment": .string(moment), "id": .int(shot.id)])
    } ?? .null
    return .object([
      "enabled": .bool(vpn.enabled), "phase": .string(phase),
      "ear": ear.map { .string($0) } ?? .null,
      "interface": status.interface.map { .string($0) } ?? .null,
      "failed_seen": .bool(status.failedSeen), "revealed": .bool(ui.vpnRevealed),
      "one_shot": oneShot,
    ])
  }

  func debugUIState() -> JSONValue {
    let live = hasSessions
    let rectJSON = { (r: NSRect) -> JSONValue in
      .array([r.minX, r.minY, r.width, r.height].map { .double(Double($0)) })
    }
    let surf: [JSONValue] = surfaces.values.sorted { $0.displayID < $1.displayID }.map { s in
      let i = s.island
      return .object([
        "display": .int(Int(s.displayID)), "primary": .bool(s.state.isPrimary),
        "has_notch": .bool(s.state.geometry.hasNotch), "mode": .string(s.state.mode.rawValue),
        "visible": .bool(s.state.visible), "key": .bool(s.panel.isKeyWindow),
        "ignores_mouse_events": .bool(s.panel.ignoresMouseEvents),
        "stationary_guard": .bool(s.pointerAtAppear != nil),
        "occluded": .bool(!s.panel.occlusionState.contains(.visible)),
        "rect": rectJSON(s.boundingRect(hasSessions: live)),
        "hit_rects": .array(s.hitRects(hasSessions: live).map(rectJSON)),
        "window": rectJSON(s.panel.frame),
        "island": .object([
          "top_width": .double(Double(i.topWidth)), "body_width": .double(Double(i.bodyWidth)),
          "height": .double(Double(i.height)),
          "wing_side": .double(Double(s.state.wingSide)),
          "body_expanded": .double(Double(s.state.bodyHeight[.expanded] ?? -1)),
          "band": .double(Double(s.state.geometry.bandHeight))
        ]),
        "screen": rectJSON(s.state.geometry.screenFrame),
        "notch": .array([
          .double(Double(s.state.geometry.notchWidth)),
          .double(Double(s.state.geometry.notchHeight))
        ])
      ])
    }
    let peek: JSONValue = ui.peek.map { p in
      .object([
        "kind": .string(p.kind.rawValue), "sessions": .array(p.sessionIDs.map { .string($0) }),
        "card": p.cardID.map { .string($0) } ?? .null
      ])
    } ?? .null
    return .object([
      "surfaces": .array(surf), "active_display": activeID.map { .int(Int($0)) } ?? .null,
      "expanded_display": expandedID.map { .int(Int($0)) } ?? .null, "peek": peek,
      "wings": ui.wings.map { w in
        .object([
          "style": .string(w.style.rawValue), "mark": .string(w.mark.rawValue),
          "count": .int(w.count), "mark_only": .bool(wings.markOnly),
          "marks": .array(wings.marks.map { .string($0.id) }),
        ])
      } ?? .null,
      "focus": .object([
        "on": .bool(settings.focusOn), "shortcuts": .bool(settings.focusActive),
        "file": .string(settings.systemFocus.rawValue),
        "file_readable": .bool(settings.systemFocus.readable),
        "file_watched": .bool(systemFocusWatcher?.watching ?? false),
        "file_error": systemFocusWatcher?.lastError.map { .string($0) } ?? .null,
        "file_path": systemFocusWatcher.map { .string($0.path) } ?? .null,
      ]),
      "mode": .object([
        "chosen": .string(settings.alertMode.rawValue),
        "now": .string(settings.alertState.mode.rawValue),
        "reason": settings.alertState.reason.map { .string($0.rawValue) } ?? .null,
        "floor": .string(settings.alertState.floor.rawValue),
        "dnd_means": .string(settings.dndMeans.rawValue),
        "detect_calls": .bool(settings.detectCalls),
        "microphone": .bool(settings.micInUse), "camera": .bool(settings.cameraInUse),
        "microphone_ending": .bool(settings.micEnding),
        "camera_ending": .bool(settings.cameraEnding),
        "raw_microphone": callWatcher.map { .bool($0.raw.microphone) } ?? .null,
        "raw_camera": callWatcher.map { .bool($0.raw.camera) } ?? .null,
      ]),
      "module_notes": .object(debugNotesFired.mapValues { .int($0) }),
      "vpn": debugVPN(),
      "display_mode": .string(settings.displayMode.rawValue),
      "density": .string(settings.density.rawValue), "pinned": .bool(ui.pinned),
      "key_mode": .bool(ui.keyMode),
      "pomodoro_chooser": .bool(ui.pomoChooser),
      "quick_settings": .bool(ui.quickSettings),
      "timer_alarm": modules.timerAlarm.map {
        .object(["muted": .bool($0.muted), "trackpad": .bool(modules.trackpadWatching)])
      } ?? .null,
      "timer": .string({
        switch modules.timer.state {
        case .idle: return "idle"
        case .running: return "running"
        case .paused: return "paused"
        case .finished: return "finished"
        }
      }()),
      // The running Pomodoro's layout ("25/5/15x4"), nil with none.
      "pomodoro": modules.pomodoro.map {
        .string("\($0.focusMinutes)/\($0.shortMinutes)/\($0.longMinutes)x\($0.roundsBeforeLong)")
      } ?? .null,
      "selected_card": ui.selectedCardID.map { .string($0) } ?? .null,
      "slot_card": RowKind.slotCard(store: store, ui: ui).map { .string($0.id) } ?? .null,
      "more_card": ui.moreCardID.map { .string($0) } ?? .null,
      "read_to_end": .array(ui.readToEnd.sorted().map { .string($0) }),
      "opened_cards": .array(ui.openedCards.sorted().map { .string($0) }),
      "rule_read": .array(ui.ruleRead.sorted().map { .string($0) }),
      "read_trigger": .object(ui.readTrigger.mapValues { .string($0) }),
      "key_latched": .bool(keyGate.latchedKey != nil),
      "frozen_order": ui.frozenOrder.map { .array($0.map { .string($0) }) } ?? .null,
      "removal_arm_delay": .double(store.removalArmDelay),
      "selected_session": ui.selectedSessionID.map { .string($0) } ?? .null,
      "frozen": .bool(ui.frozenOrder != nil),
      "hotkey_status": .int(Int(hotKeys?.status[.panel] ?? -1)),
      "shortcuts": .object(Dictionary(uniqueKeysWithValues: HotKeyRole.allCases.map { role in
        ("\(role)", JSONValue.object([
          "keys": .string(settings.shortcut(role).display),
          "registered": .bool(hotKeys?.isRegistered(role) ?? false),
          "status": .int(Int(hotKeys?.status[role] ?? -1)),
          "down": .bool(latches[role]?.isDown ?? false)
        ]))
      })),
      "shown_request": shownRequest().map { r in
        .object([
          "card": .string(r.cardID), "in_peek": .bool(r.inPeek), "armed": .bool(r.armed),
          "risky": .bool(r.risky), "fully_visible": .bool(r.fullyVisible)
        ])
      } ?? .null,
      "key_hold": keyHold.map { .string($0.cardID) } ?? .null,
      "hold_hint": ui.holdHintCardID.map { .string($0) } ?? .null,
      "shortcut_open": .bool(ui.shortcutOpen),
      "shortcut_hint": ui.shortcutHint.map { .string($0) } ?? .null,
      "peek_duration": .string(settings.peekDuration.rawValue),
      "peek_until": wings.nextChange.map { .double($0.timeIntervalSinceNow) } ?? .null,
      "poll_timer": .bool(pollTimer != nil),
      "tab_order": .object(store.tabOrder.mapValues { .int($0) }),
      "panel_order": .array(store.panelOrder.map { .string($0.id) }),
      "dragging_row": ui.draggingRowID.map { .string($0) } ?? .null,
      "status_line": .array(store.statusLine.map {
        .object([
          "session": .string($0.sessionID), "state": .string($0.state.rawValue),
          "here": .bool(store.hereSessionIDs.contains($0.sessionID))
        ])
      }),
      "ghostty_consent": .object([
        "status": ui.ghosttyAutomation.map { .int(Int($0)) } ?? .null,
        "missing": .bool(ui.ghosttyConsent.missing), "asking": .bool(ui.consentAsking),
        "override": .bool(consentOverride != nil),
        "action": .string(consentAction().rawValue),
        "last": lastConsent.map {
          .object(["action": .string($0.action.rawValue), "dry_run": .bool($0.dryRun)])
        } ?? .null
      ]),
      "focus_hint": ui.focusHint.map { .string($0) } ?? .null,
      "peek_surface": peekSurfaceID.map { .int(Int($0)) } ?? .null,
      "shelf": .object([
        "enabled": .bool(settings.shelfEnabled), "items": .int(modules.shelf.shelf.items.count),
        "polling": .bool(modules.shelf.isPolling),
      ]),
      "log": .array(debugLog.map { .string($0) })
    ])
  }

  /// Debug only (CLAUDE_NOTCH_DEBUG=1): the last 30 mode / key / collapse events.
  private var debugLog: [String] = []
  private func log(_ s: @autoclosure () -> String) {
    guard Self.debugEnabled else { return }
    debugLog.append(s())
    if debugLog.count > 30 { debugLog.removeFirst() }
  }

  /// Debug: POST /debug/ui {mode, surface, pin, freeze, density, display_mode,
  /// active_display, select_card, open_card, more_card} and /debug/key {key, hotkey, key_mode,
  /// phase: down | up | press, repeat}.
  func debugCommand(_ route: String, _ json: JSONValue) -> JSONValue {
    if route == "key" {
      if json["hotkey"] == .bool(true) { hotKeyPressed() }
      // {"global": "allow" | "deny" | "panel", "phase": "down" | "up" | "press"}: the same
      // path as the Carbon hot key events.
      if let g = json["global"]?.stringValue {
        let role: HotKeyRole? = HotKeyRole.allCases.first { "\($0)" == g }
        let phase = json["phase"]?.stringValue ?? "press"
        if let role {
          debugKeyless = true
          defer { debugKeyless = false }
          if phase != "up" { hotKeyEvent(role, pressed: true) }
          if phase != "down" { hotKeyEvent(role, pressed: false) }
        }
      }
      // The Pomodoro chooser, without making it key (tests must not take the user's keyboard).
      if json["pomodoro_chooser"] == .bool(true) { openPomodoroChooser(makeKey: false) }
      // Keyboard mode without making the panel key (tests must not take the user's keyboard).
      if json["key_mode"] == .bool(true), let id = activeID ?? primaryID {
        ui.keyMode = true
        keyGate.reset()
        ui.keysArmedAt = Date().addingTimeInterval(0.35)
        expand(id, reason: .hotkey)
      }
      if let key = json["key"]?.stringValue {
        let map: [String: (UInt16, Bool, Bool)] = [
          "cmd_return": (36, true, false), "cmd_shift_return": (36, true, true),
          "cmd_delete": (51, true, false), "left": (123, false, false),
          "right": (124, false, false), "down": (125, false, false), "up": (126, false, false),
          "esc": (53, false, false), "return": (36, false, false), "space": (49, false, false),
          "1": (18, false, false), "2": (19, false, false), "3": (20, false, false),
          "4": (21, false, false)
        ]
        // phase: "down", "up" or (default) a full press; repeat: an auto-repeat key-down.
        let phase = json["phase"]?.stringValue ?? "press"
        if let (code, cmd, shift) = map[key], ui.keyMode {
          if phase != "up" {
            press(keyCode: code, command: cmd, shift: shift,
              isRepeat: json["repeat"] == .bool(true))
          }
          if phase != "down" { keyGate.keyUp(keyCode: code) }
        }
      }
      return debugUIState()
    }
    if let f = json["freeze"], case .bool(let b) = f { debugFreeze = b }
    if json["shortcut_hint"] == .bool(true) { settings.shortcutHintSeen = false }
    if let d = json["peek_duration"]?.stringValue, let v = PeekDuration(rawValue: d) {
      settings.peekDuration = v
    }
    if case .bool(let b)? = json["wings_mark_only"] {
      settings.wingsMarkOnly = b
      wings.markOnly = b
    }
    if json["open_settings"] == .bool(true) { openSettings() }
    // The modes: {"alert_mode": "quiet"}, {"dnd_means": "meeting"}, {"detect_calls": false},
    // {"focus_active": true} (the backup Focus value), and the call signals a demo instance
    // takes instead of a watcher: {"calls": {"microphone": true, "camera": false}}.
    if let m = json["alert_mode"]?.stringValue, let v = AlertMode(rawValue: m) {
      settings.alertMode = v
    }
    if let m = json["dnd_means"]?.stringValue, let v = AlertMode(rawValue: m), v != .normal {
      settings.dndMeans = v
    }
    if case .bool(let b)? = json["detect_calls"] { settings.detectCalls = b }
    if case .bool(let b)? = json["focus_active"] { settings.focusActive = b }
    if let calls = json["calls"], NotchSettings.isDemo {
      if case .bool(let b)? = calls["microphone"] { settings.micInUse = b }
      if case .bool(let b)? = calls["camera"] { settings.cameraInUse = b }
      if case .bool(let b)? = calls["microphone_ending"] { settings.micEnding = b }
      if case .bool(let b)? = calls["camera_ending"] { settings.cameraEnding = b }
    }
    // Quick settings in the open panel (the panel opens first when it is closed).
    if json["quick_settings"] == .bool(true) {
      if expandedID == nil, let id = primaryID { expand(id, reason: .click) }
      if expandedID != nil, !ui.quickSettings { toggleQuickSettings() }
    }
    // {"set_shortcut": {"role": "allow", "keys": [keyCode, carbonModifiers]}} (the recorder's
    // path) and {"reset_shortcuts": true}.
    var shortcutError: JSONValue = .null
    if let spec = json["set_shortcut"], let name = spec["role"]?.stringValue,
      let role = HotKeyRole.allCases.first(where: { "\($0)" == name }),
      case .array(let keys)? = spec["keys"], keys.count == 2,
      case .int(let code) = keys[0], case .int(let mods) = keys[1]
    {
      shortcutError = setShortcut(role, KeyCombo(keyCode: UInt32(code), modifiers: UInt32(mods)))
        .map { .string($0) } ?? .string("ok")
    }
    if json["reset_shortcuts"] == .bool(true) { resetShortcuts() }
    if json["close_settings"] == .bool(true) { settingsWindow?.close() }
    // {"ghostty_consent": -1744 | -1743 | 0 | null}: show that status (null: the real one).
    if let c = json["ghostty_consent"] {
      if case .int(let v) = c {
        consentOverride = Int32(v)
        ui.ghosttyAutomation = Int32(v)
      } else {
        consentOverride = nil
        refreshConsent()
      }
    }
    // {"consent": "dry_run"}: what clicking "Grant Ghostty permission" would do, without doing it.
    if json["consent"]?.stringValue == "dry_run" { ghosttyConsent(dryRun: true) }
    if let d = json["density"]?.stringValue, let v = Density(rawValue: d) { settings.density = v }
    if let d = json["display_mode"]?.stringValue, let v = DisplayMode(rawValue: d) {
      settings.displayMode = v
    }
    if let p = json["pin"], case .bool(let b) = p { ui.pinned = b }
    // Debug: the VPN clasp/footer click ("which VPN"), for snapshots and e2e.
    if case .bool(let b)? = json["vpn_reveal"] { ui.vpnRevealed = b }
    // {"hide": "<session id>"} / {"unhide_all": true}: the row's hide button and "Show all".
    if let id = json["hide"]?.stringValue { store.hide(sessionID: id) }
    if json["unhide_all"] == .bool(true) { store.unhideAll() }
    // {"pin_chat": "<session id>"}: the row's pin button (pins, or unpins a pinned chat).
    // {"reorder": ["<id>", ...]}: a row dropped, the new order of its group's rows.
    if let id = json["pin_chat"]?.stringValue {
      store.togglePin(sessionID: id)
      refreezeShownOrder()
    }
    if case .array(let items)? = json["reorder"] {
      store.reorder(group: items.compactMap(\.stringValue))
      refreezeShownOrder()
    }
    // {"mark_seen": "<session id>"}: as looking at the chat does.
    if let id = json["mark_seen"]?.stringValue { store.markSeen(sessionID: id) }
    // {"focused_tty": "/dev/ttysNNN" | null}: the terminal the user is in (its chats' segments
    // get the "you are here" base), as following Ghostty's focused tab sets it.
    if let t = json["focused_tty"] { store.setFocusedTTY(t.stringValue) }
    // {"shelf_open": true|false}; {"shelf_add_file": "/abs/path"} adds a file without the
    // clipboard (as a file dropped on the panel does).
    if case .bool(let b)? = json["shelf_open"] { ui.shelfOpen = b }
    if let path = json["shelf_add_file"]?.stringValue, path.hasPrefix("/") {
      modules.shelf.addFiles([URL(fileURLWithPath: path)])
    }
    if let a = json["active_display"] {
      if case .int(let v) = a {
        forcedActiveID = CGDirectDisplayID(v)
      } else {
        forcedActiveID = nil
      }
      rebuildSurfaces()
    }
    if let m = json["module_note"], let title = m["title"]?.stringValue,
      let source = ModuleNote.Source(rawValue: m["source"]?.stringValue ?? "calendar")
    {
      var level: Double?
      if case .double(let v)? = m["level"] { level = v }
      moduleNote(
        ModuleNote(
          source: source, id: "debug:\(Date().timeIntervalSince1970)", title: title,
          subtitle: m["subtitle"]?.stringValue, digits: m["digits"]?.stringValue,
          unit: m["unit"]?.stringValue, level: level, validUntil: Date().addingTimeInterval(60)))
    }
    if json["timer_toggle"] != nil { modules.toggleTimer() }
    if json["pomodoro_start"] != nil { modules.startPomodoro() }
    if json["timer_end_soon"] != nil { modules.debugEndSoon() }
    if json["timer_reset"] != nil { modules.resetTimer() }
    // {"menu_reach": 300 | null}: the front app's menu width the ears beside the notch plan
    // around (the test copy has no Accessibility access to read it).
    if let r = json["menu_reach"] {
      if case .int(let v) = r {
        modules.desktop.debugMenuReach = CGFloat(v)
      } else {
        modules.desktop.debugMenuReach = nil
      }
    }
    // Debug: answer the oldest held question with the given label(s) for every question.
    if let label = json["answer_question"]?.stringValue, let q = store.questions.first {
      let answers = Dictionary(uniqueKeysWithValues: q.questions.map { ($0.question, [label]) })
      answerQuestion(q.id, answers)
    }
    if let id = json["select_card"]?.stringValue { selectCard(id) }
    if let id = json["open_card"]?.stringValue { ui.openedCards.insert(id) }
    if let id = json["more_card"]?.stringValue { setMore(id) }
    if let mode = json["mode"]?.stringValue {
      let target: CGDirectDisplayID? = json["surface"]?.stringValue == "secondary"
        ? surfaces.values.first(where: { !$0.state.isPrimary })?.displayID : primaryID
      switch mode {
      case "expanded": if let target { expand(target, reason: .click) }
      case "collapsed":
        // Debug: back to the bare notch, lingering marks included.
        wings.clearAll()
        debugDroppedMarks = Set(openMarks(at: Date()).map(\.id))
        collapse()
      default: break
      }
    }
    refresh()
    guard shortcutError != .null, case .object(var state) = debugUIState() else {
      return debugUIState()
    }
    state["shortcut_error"] = shortcutError
    return .object(state)
  }

  /// Debug aid: the primary panel content over a gray backdrop, as PNG.
  func snapshotPNG() -> Data? {
    guard let id = primaryID, let view = surfaces[id]?.hostingView else { return nil }
    let bounds = view.bounds
    guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
    view.cacheDisplay(in: bounds, to: rep)
    return rep.representation(using: .png, properties: [:])
  }
}
