import Foundation
import XCTest

@testable import ClaudeNotchCore

// VPN state in the notch: the pure logic (VPN.swift). The sender script and the strings are in
// VPNSenderScriptTests.swift.

/// 2026-12-03 09:41:00 UTC plus `seconds`: the footer tests read "09:41" in UTC.
private func at(_ seconds: TimeInterval = 0) -> Date {
  let c = DateComponents(year: 2026, month: 12, day: 3, hour: 9, minute: 41, second: 0)
  var cal = Calendar(identifier: .gregorian)
  cal.timeZone = TimeZone(identifier: "UTC")!
  return cal.date(from: c)!.addingTimeInterval(seconds)
}

private let utc = TimeZone(identifier: "UTC")!
private let work = VPNTunnel(interface: "utun4", address: "10.8.0.6")

// MARK: - Settings

final class VPNModuleTests: XCTestCase {
  func testOnByDefaultUnderModuleVPN() {
    XCTAssertEqual(VPNModule.defaultsKey, "module.vpn")
    XCTAssertTrue(VPNModule.fallback)
    XCTAssertTrue(VPNModule.enabled(stored: nil), "a fresh install has the VPN module on")
    XCTAssertTrue(VPNModule.enabled(stored: "garbage"), "an unknown value falls back to on")
  }

  func testStoredChoice() {
    XCTAssertFalse(VPNModule.enabled(stored: false))
    XCTAssertFalse(VPNModule.enabled(stored: NSNumber(value: false)))
    XCTAssertTrue(VPNModule.enabled(stored: true))
  }
}

// MARK: - Interfaces

final class VPNInterfaceRuleTests: XCTestCase {
  func testTunnelNames() {
    for name in ["utun0", "utun4", "ipsec0", "ppp0", "tun0", "tap1"] {
      XCTAssertTrue(VPNInterfaceRule.hasTunnelName(name), name)
    }
    for name in ["en0", "en5", "lo0", "bridge0", "awdl0", "llw0", "gif0", "stf0", "anpi0", ""] {
      XCTAssertFalse(VPNInterfaceRule.hasTunnelName(name), name)
    }
  }

  func testLinkLocalIPv6() {
    XCTAssertTrue(VPNInterfaceRule.isLinkLocalIPv6("fe80::1"))
    XCTAssertTrue(VPNInterfaceRule.isLinkLocalIPv6("fe80::ce81:b1c:bd2c:69e%utun3"))
    XCTAssertTrue(VPNInterfaceRule.isLinkLocalIPv6("FE80::1"))
    XCTAssertTrue(VPNInterfaceRule.isLinkLocalIPv6("febf::1"), "fe80::/10 runs to febf")
    XCTAssertFalse(VPNInterfaceRule.isLinkLocalIPv6("fec0::1"))
    XCTAssertFalse(VPNInterfaceRule.isLinkLocalIPv6("fd7a:115c:a1e0::1"), "unique local counts as an address")
    XCTAssertFalse(VPNInterfaceRule.isLinkLocalIPv6("2001:db8::5"))
    XCTAssertFalse(VPNInterfaceRule.isLinkLocalIPv6("::1"))
  }

  /// macOS's own utun interfaces are up and running with only an fe80:: address: not a VPN.
  func testLinkLocalOnlyUtunIsNotAVPN() {
    let system = VPNInterface(
      name: "utun0", isUp: true, isRunning: true, ipv6: ["fe80::ce81:b1c:bd2c:69e%utun0"])
    XCTAssertFalse(VPNInterfaceRule.isTunnel(system))
    XCTAssertNil(VPNInterfaceRule.tunnel(in: [system]))
  }

  /// A stale utun keeps its IPv4 address without IFF_UP: not a VPN.
  func testIPv4WithoutUpIsNotAVPN() {
    let stale = VPNInterface(name: "utun6", isUp: false, isRunning: true, ipv4: ["10.8.0.6"])
    XCTAssertFalse(VPNInterfaceRule.isTunnel(stale))
    let notRunning = VPNInterface(name: "utun6", isUp: true, isRunning: false, ipv4: ["10.8.0.6"])
    XCTAssertFalse(VPNInterfaceRule.isTunnel(notRunning))
  }

  func testUpRunningUtunWithIPv4IsAVPN() {
    let up = VPNInterface(name: "utun4", isUp: true, isRunning: true, ipv4: ["10.8.0.6"])
    XCTAssertTrue(VPNInterfaceRule.isTunnel(up))
    XCTAssertEqual(
      VPNInterfaceRule.tunnel(in: [up]), VPNTunnel(interface: "utun4", address: "10.8.0.6"))
  }

  func testUtunWithAGlobalIPv6IsAVPN() {
    let v6 = VPNInterface(
      name: "utun5", isUp: true, isRunning: true, ipv6: ["fe80::1%utun5", "fd7a:115c:a1e0::1"])
    XCTAssertTrue(VPNInterfaceRule.isTunnel(v6))
    XCTAssertEqual(VPNInterfaceRule.tunnel(in: [v6])?.address, "fd7a:115c:a1e0::1")
  }

  func testOtherTunnelNamesCount() {
    for name in ["ppp0", "ipsec0", "tun0", "tap0"] {
      let i = VPNInterface(name: name, isUp: true, isRunning: true, ipv4: ["10.8.0.6"])
      XCTAssertTrue(VPNInterfaceRule.isTunnel(i), name)
    }
  }

  func testEthernetAndWiFiNeverCount() {
    let en0 = VPNInterface(name: "en0", isUp: true, isRunning: true, ipv4: ["192.168.1.20"])
    XCTAssertFalse(VPNInterfaceRule.isTunnel(en0))
    XCTAssertNil(VPNInterfaceRule.tunnel(in: [en0]))
  }

  func testPicksTheTunnelWithIPv4ThenTheLowestNumber() {
    let system = VPNInterface(name: "utun0", isUp: true, isRunning: true, ipv6: ["fe80::1%utun0"])
    let v6Only = VPNInterface(name: "ppp0", isUp: true, isRunning: true, ipv6: ["2001:db8::5"])
    let utun10 = VPNInterface(name: "utun10", isUp: true, isRunning: true, ipv4: ["10.9.0.2"])
    let utun2 = VPNInterface(name: "utun2", isUp: true, isRunning: true, ipv4: ["10.8.0.6"])
    let en0 = VPNInterface(name: "en0", isUp: true, isRunning: true, ipv4: ["192.168.1.20"])
    XCTAssertEqual(
      VPNInterfaceRule.tunnel(in: [en0, system, v6Only, utun10, utun2])?.interface, "utun2")
    XCTAssertEqual(VPNInterfaceRule.tunnel(in: [en0, system, v6Only])?.interface, "ppp0")
  }

  func testServiceNameIsAttached() {
    let up = VPNInterface(name: "utun4", isUp: true, isRunning: true, ipv4: ["10.8.0.6"])
    XCTAssertEqual(
      VPNInterfaceRule.tunnel(in: [up], serviceNames: ["utun4": "Work VPN", "en0": "Wi-Fi"]),
      VPNTunnel(interface: "utun4", address: "10.8.0.6", serviceName: "Work VPN"))
  }
}

final class VPNServiceNamesTests: XCTestCase {
  func testMapsInterfacesToUserDefinedNames() {
    let map = VPNServiceNames.byInterface(
      interfaceByService: ["A1": "utun4", "B2": "en0", "C3": "utun7"],
      nameByService: ["A1": "Work VPN", "B2": "Wi-Fi"])
    XCTAssertEqual(map, ["utun4": "Work VPN", "en0": "Wi-Fi"], "a service without a name is skipped")
  }

  func testNamesAreCleanedAndCut() {
    let long = String(repeating: "x", count: 60)
    let map = VPNServiceNames.byInterface(
      interfaceByService: ["A1": "utun4", "B2": "utun5", "C3": "utun6"],
      nameByService: ["A1": "Work\u{7}\nVPN", "B2": "   ", "C3": long])
    XCTAssertEqual(map["utun4"], "Work VPN")
    XCTAssertNil(map["utun5"], "a name that cleans to nothing is skipped")
    XCTAssertEqual(map["utun6"], String(repeating: "x", count: VPNReport.maxName))
  }

  func testServiceNamesAreBoundedLikeReports() {
    let map = VPNServiceNames.byInterface(
      interfaceByService: ["A1": "utun4", "B2": "utun5", "C3": "utun6"],
      nameByService: [
        "A1": "Corp" + String(repeating: "\u{301}", count: 500),
        "B2": "\u{3164}",
        "C3": "VPN " + String(repeating: "\u{1100}", count: 300),
      ])
    XCTAssertEqual(map["utun4"], "Corp\u{301}\u{301}\u{301}")
    XCTAssertNil(map["utun5"], "a blank name is no name")
    XCTAssertEqual(map["utun6"], "VPN ", "the oversized character is left out")
  }

  func testTwoServicesOnOneInterfaceTakeTheSmallerID() {
    let map = VPNServiceNames.byInterface(
      interfaceByService: ["B": "utun4", "A": "utun4"], nameByService: ["A": "First", "B": "Second"])
    XCTAssertEqual(map, ["utun4": "First"])
  }
}

// MARK: - Sender reports

final class VPNTextTests: XCTestCase {
  func testClean() {
    XCTAssertEqual(VPNText.clean("Work VPN"), "Work VPN")
    XCTAssertEqual(VPNText.clean("  Work \t VPN \n"), "Work VPN", "whitespace controls become one space")
    XCTAssertEqual(VPNText.clean("Work\u{7}VPN"), "WorkVPN", "other controls are removed")
    XCTAssertEqual(VPNText.clean("a\u{1B}[31mb"), "a[31mb", "an escape sequence loses its ESC")
    XCTAssertEqual(VPNText.clean("abc\u{202E}def"), "abcdef", "bidi overrides are removed")
    XCTAssertEqual(VPNText.clean("a\u{200B}b"), "ab", "zero-width characters are removed")
    XCTAssertEqual(VPNText.clean("a\u{2028}b"), "a b")
    XCTAssertEqual(VPNText.clean("a\u{85}b"), "a b")
    XCTAssertEqual(VPNText.clean("İş VPN’i"), "İş VPN’i", "letters of any language stay")
    XCTAssertNil(VPNText.clean(""))
    XCTAssertNil(VPNText.clean(" \n\t\u{7}"))
  }

  /// A tower of combining marks ("Zalgo" text) would draw far above and below the line.
  func testCombiningMarksAreCappedInARow() throws {
    let tower = "a" + String(repeating: "\u{301}", count: 900) + "b"
    let cleaned = try XCTUnwrap(VPNText.clean(tower))
    XCTAssertEqual(cleaned, "a\u{301}\u{301}\u{301}b")
    XCTAssertEqual(
      VPNText.clean("Vie\u{302}\u{323}t"), "Vie\u{302}\u{323}t", "real text keeps its marks")
    XCTAssertEqual(VPNText.clean("1\u{FE0F}\u{20E3}"), "1\u{FE0F}\u{20E3}", "a keycap emoji")
    XCTAssertEqual(VPNText.clean("ş"), "ş")
  }

  /// Blank letters that draw nothing are spaces, so a name of only them is no name.
  func testBlankFillersAreSpaces() {
    XCTAssertNil(VPNText.clean("\u{3164}\u{3164}"))
    XCTAssertNil(VPNText.clean("\u{2800}"))
    XCTAssertNil(VPNText.clean("\u{115F}\u{1160} \u{FFA0}"))
    XCTAssertEqual(VPNText.clean("Work\u{3164}VPN"), "Work VPN")
  }

  /// One character can hold any number of scalars (a run of Hangul leading consonants is one
  /// grapheme cluster), so the limits also count scalars.
  func testLimitsAlsoCountScalars() {
    let jamo = String(repeating: "\u{1100}", count: 200)
    XCTAssertEqual(jamo.count, 1, "one character")
    XCTAssertFalse(VPNText.fits(jamo, limit: 40))
    XCTAssertTrue(VPNText.fits(String(repeating: "n", count: 40), limit: 40))
    XCTAssertEqual(VPNText.prefix("abc", limit: 2), "ab")
    XCTAssertEqual(VPNText.prefix(jamo, limit: 40), "", "the one character is too big")
    XCTAssertEqual(VPNText.prefix("ab" + jamo, limit: 40), "ab")
  }
}

final class VPNReportTests: XCTestCase {
  private func parse(_ json: String) -> VPNReport? {
    VPNReport.parse(Data(json.utf8))
  }

  func testEveryState() {
    for state in VPNReport.State.allCases {
      XCTAssertEqual(parse(#"{"state":"\#(state.rawValue)"}"#), VPNReport(state: state))
    }
    XCTAssertEqual(VPNReport.State.allCases.map(\.rawValue),
      ["connecting", "connected", "failed", "disconnected"])
  }

  func testNameAndReason() {
    XCTAssertEqual(
      parse(#"{"state":"failed","name":"Work VPN","reason":"login rejected","extra":1}"#),
      VPNReport(state: .failed, name: "Work VPN", reason: "login rejected"))
    XCTAssertEqual(
      parse(#"{"state":"connected","name":null,"reason":null}"#), VPNReport(state: .connected))
  }

  func testBadState() {
    XCTAssertNil(parse(#"{"state":"up"}"#))
    XCTAssertNil(parse(#"{"state":"Connected"}"#), "states are exact and lowercase")
    XCTAssertNil(parse(#"{"state":" connected"}"#))
    XCTAssertNil(parse(#"{"state":1}"#))
    XCTAssertNil(parse(#"{"state":null}"#))
    XCTAssertNil(parse(#"{"name":"Work VPN"}"#), "state is required")
  }

  func testMissingOrMalformedBody() {
    XCTAssertNil(VPNReport.parse(Data()))
    XCTAssertNil(parse("null"))
    XCTAssertNil(parse(#"["connected"]"#))
    XCTAssertNil(parse(#""connected""#))
    XCTAssertNil(parse(#"{"state":"connected""#))
    XCTAssertNil(parse("state=connected"))
  }

  func testOversizedBody() {
    let padding = String(repeating: " ", count: VPNReport.maxBody)
    XCTAssertNil(parse(#"{"state":"connected"}"# + padding))
  }

  func testWrongTypes() {
    XCTAssertNil(parse(#"{"state":"connected","name":5}"#))
    XCTAssertNil(parse(#"{"state":"failed","reason":{"text":"x"}}"#))
    XCTAssertNil(parse(#"{"state":"failed","reason":["x"]}"#))
  }

  func testLengthLimits() {
    let name40 = String(repeating: "n", count: 40)
    let reason80 = String(repeating: "r", count: 80)
    XCTAssertEqual(
      parse(#"{"state":"failed","name":"\#(name40)","reason":"\#(reason80)"}"#)?.name, name40)
    XCTAssertEqual(
      parse(#"{"state":"failed","name":"\#(name40)","reason":"\#(reason80)"}"#)?.reason, reason80)
    XCTAssertNil(parse(#"{"state":"connected","name":"\#(name40)n"}"#), "41 characters")
    XCTAssertNil(parse(#"{"state":"failed","reason":"\#(reason80)r"}"#), "81 characters")
    // Characters, not bytes: 40 Turkish letters are 80 bytes.
    let turkish = String(repeating: "ş", count: 40)
    XCTAssertEqual(parse(#"{"state":"connected","name":"\#(turkish)"}"#)?.name, turkish)
  }

  /// Under the body cap, one character with hundreds of marks or scalars still fits a count of
  /// characters: the marks are capped, and the scalars are counted too.
  func testOversizedCharactersAreBounded() throws {
    // 400 marks in each field: about 1,600 bytes, under the 2,048-byte body cap.
    let marks = String(repeating: "\u{301}", count: 400)
    let report = try XCTUnwrap(
      parse(#"{"state":"failed","name":"a\#(marks)","reason":"b\#(marks)"}"#))
    XCTAssertEqual(report.name, "a\u{301}\u{301}\u{301}")
    XCTAssertEqual(report.reason, "b\u{301}\u{301}\u{301}")
    let jamo = String(repeating: "\u{1100}", count: 200)
    XCTAssertNil(parse(#"{"state":"failed","name":"\#(jamo)"}"#), "200 scalars in one character")
    XCTAssertEqual(
      parse(#"{"state":"failed","name":"\u3164\u2800"}"#), VPNReport(state: .failed),
      "a blank name counts as absent")
  }

  func testControlCharactersAreStripped() {
    XCTAssertEqual(
      parse(#"{"state":"failed","name":"Work\u0007 VPN","reason":"login\nrejected\u001b"}"#),
      VPNReport(state: .failed, name: "Work VPN", reason: "login rejected"))
    XCTAssertEqual(
      parse(#"{"state":"failed","name":"‮NPV","reason":"\t"}"#),
      VPNReport(state: .failed, name: "NPV"), "an empty reason counts as absent")
  }

  func testShellTextIsJustText() {
    XCTAssertEqual(
      parse(#"{"state":"failed","name":"$(rm -rf ~)","reason":"`id`; \"quoted\""}"#),
      VPNReport(state: .failed, name: "$(rm -rf ~)", reason: "`id`; \"quoted\""))
  }
}

@MainActor
private final class ReportLog {
  var all: [VPNReport] = []
}

@MainActor
final class VPNRouteTests: XCTestCase {
  private func post(
    _ router: RequestRouter, _ body: String, method: String = "POST", path: String = "/vpn"
  ) throws -> String {
    let log = ReplyLog()
    router.handle(
      HTTPRequest(method: method, target: path, headers: [:], body: Data(body.utf8)),
      HTTPResponder { log.add($0) })
    let reply = try XCTUnwrap(log.all.first ?? nil, "the router answers at once")
    return String(decoding: reply, as: UTF8.self)
  }

  func testAcceptedReport() throws {
    let router = RequestRouter(store: SessionStore())
    let got = ReportLog()
    router.vpnReport = { got.all.append($0); return true }
    let reply = try post(router, #"{"state":"failed","name":"Work VPN","reason":"login rejected"}"#)
    XCTAssertTrue(reply.hasPrefix("HTTP/1.1 200"), reply)
    XCTAssertEqual(got.all, [VPNReport(state: .failed, name: "Work VPN", reason: "login rejected")])
  }

  func testModuleOffAnswers503() throws {
    let router = RequestRouter(store: SessionStore())
    router.vpnReport = { _ in false }
    XCTAssertTrue(try post(router, #"{"state":"connected"}"#).hasPrefix("HTTP/1.1 503"))
  }

  func testNoHandlerAnswers503() throws {
    let router = RequestRouter(store: SessionStore())
    XCTAssertTrue(try post(router, #"{"state":"connected"}"#).hasPrefix("HTTP/1.1 503"))
  }

  func testInvalidReportAnswers400AndReachesNothing() throws {
    let router = RequestRouter(store: SessionStore())
    let got = ReportLog()
    router.vpnReport = { got.all.append($0); return true }
    XCTAssertTrue(try post(router, #"{"state":"up"}"#).hasPrefix("HTTP/1.1 400"))
    XCTAssertTrue(try post(router, "").hasPrefix("HTTP/1.1 400"))
    XCTAssertTrue(
      try post(router, #"{"state":"connected","name":"\#(String(repeating: "n", count: 41))"}"#)
        .hasPrefix("HTTP/1.1 400"))
    XCTAssertEqual(got.all, [])
  }

  func testOnlyPost() throws {
    let router = RequestRouter(store: SessionStore())
    router.vpnReport = { _ in true }
    XCTAssertTrue(try post(router, "", method: "GET").hasPrefix("HTTP/1.1 404"))
  }

  func testServiceUnavailableReason() {
    let text = String(decoding: HTTPResponse.build(status: 503), as: UTF8.self)
    XCTAssertTrue(text.hasPrefix("HTTP/1.1 503 Service Unavailable\r\n"), text)
  }
}

// MARK: - Tracker

final class VPNTrackerTests: XCTestCase {
  /// A tracker whose baseline saw no tunnel.
  private func idle() -> VPNTracker {
    var t = VPNTracker()
    XCTAssertNil(t.observe(nil, at: at(-100)))
    return t
  }

  /// A tracker steadily connected through `work` since at(0).
  private func connected() -> VPNTracker {
    var t = idle()
    _ = t.observe(work, at: at(0))
    XCTAssertEqual(t.advance(to: at(VPNTracker.connectDebounce)), .connected)
    return t
  }

  func testTimings() {
    XCTAssertEqual(VPNTracker.connectDebounce, 0.4)
    XCTAssertEqual(VPNTracker.flapWindow, 2)
    XCTAssertEqual(VPNTracker.droppedEarHold, 3)
    XCTAssertEqual(VPNTracker.droppedLinger, 600)
    XCTAssertEqual(VPNTracker.connectingLoopLimit, 60)
  }

  func testLaunchWithATunnelUpIsConnectedWithoutAMoment() {
    var t = VPNTracker()
    XCTAssertNil(t.observe(work, at: at(0)), "at launch the ear just appears: no click")
    XCTAssertEqual(t.status.phase, .connected(since: at(0)))
    XCTAssertEqual(t.status.address, "10.8.0.6")
    XCTAssertEqual(t.status.interface, "utun4")
    XCTAssertNil(t.nextWake(after: at(0)))
  }

  func testLaunchWithoutATunnelIsOff() {
    let t = idle()
    XCTAssertEqual(t.status, VPNStatus())
    XCTAssertNil(t.nextWake(after: at(0)))
  }

  func testATunnelIsConnectedOnlyAfterTheDebounce() {
    var t = idle()
    XCTAssertNil(t.observe(work, at: at(0)))
    XCTAssertEqual(t.status.phase, .off, "not yet: it may still lose its address")
    XCTAssertEqual(t.nextWake(after: at(0)), at(0.4))
    XCTAssertNil(t.advance(to: at(0.39)))
    XCTAssertEqual(t.advance(to: at(0.4)), .connected)
    XCTAssertEqual(t.status.phase, .connected(since: at(0)))
    XCTAssertNil(t.advance(to: at(5)), "the click plays once")
  }

  func testATunnelThatGoesWithinTheDebounceNeverConnects() {
    var t = idle()
    _ = t.observe(work, at: at(0))
    XCTAssertNil(t.observe(nil, at: at(0.2)))
    XCTAssertNil(t.advance(to: at(1)))
    XCTAssertEqual(t.status.phase, .off)
    XCTAssertNil(t.nextWake(after: at(1)))
  }

  func testDownAndUpWithinTwoSecondsIsNoChange() {
    var t = connected()
    XCTAssertNil(t.observe(nil, at: at(10)))
    XCTAssertEqual(t.status.phase, .connected(since: at(0)), "the drop waits for the flap window")
    XCTAssertEqual(t.nextWake(after: at(10)), at(12))
    XCTAssertNil(t.observe(work, at: at(11.5)))
    XCTAssertNil(t.advance(to: at(20)), "no drop and no click")
    XCTAssertEqual(t.status.phase, .connected(since: at(0)))
  }

  func testDownForTwoSecondsIsADrop() {
    var t = connected()
    _ = t.observe(nil, at: at(10))
    XCTAssertNil(t.advance(to: at(11.99)))
    XCTAssertEqual(t.advance(to: at(12)), .dropped)
    XCTAssertEqual(
      t.status.phase, .dropped(at: at(10), noticed: at(12)),
      "the panel says when it went down; the ear counts from when the drop was known")
  }

  /// A drop the interfaces saw is known only after the flap window: the ear still holds its
  /// full 3 s from then, as for a reported one.
  func testADroppedEarHoldsThreeSecondsFromWhenTheDropIsKnown() {
    var t = connected()
    _ = t.observe(nil, at: at(10))
    XCTAssertEqual(t.advance(to: at(12)), .dropped)
    XCTAssertEqual(t.nextWake(after: at(12)), at(15), "the dropped ear leaves 3 s after the moment")
    XCTAssertEqual(VPNEar.look(t.status, mode: .normal, at: at(14.9)), .dropped)
    XCTAssertNil(VPNEar.look(t.status, mode: .normal, at: at(15)))
    XCTAssertEqual(t.nextWake(after: at(15)), at(612), "the panel line goes 10 minutes after it")
    XCTAssertEqual(
      VPNFooter.make(t.status, revealed: false, at: at(13), timeZone: utc)?.line,
      "VPN dropped at 09:41")
  }

  func testDroppedLingersTenMinutesThenOff() {
    var t = connected()
    XCTAssertEqual(t.receive(VPNReport(state: .disconnected), at: at(10)), .dropped)
    XCTAssertEqual(t.status.phase, .dropped(at: at(10), noticed: at(10)))
    XCTAssertNil(t.observe(nil, at: at(10.5)), "the tunnel goes too")
    XCTAssertEqual(t.nextWake(after: at(10.5)), at(13), "the dropped ear leaves")
    XCTAssertEqual(t.nextWake(after: at(13)), at(610), "the panel line goes")
    XCTAssertNil(t.advance(to: at(609)))
    XCTAssertEqual(t.status.phase, .dropped(at: at(10), noticed: at(10)))
    XCTAssertNil(t.advance(to: at(610)))
    XCTAssertEqual(t.status.phase, .off)
    XCTAssertNil(t.nextWake(after: at(610)))
  }

  func testConnectingThenTheTunnelClicks() {
    var t = idle()
    XCTAssertEqual(
      t.receive(VPNReport(state: .connecting, name: "Work VPN"), at: at(0)), .connecting)
    XCTAssertEqual(t.status.phase, .connecting(since: at(0), heard: at(0)))
    XCTAssertEqual(t.status.name, "Work VPN")
    XCTAssertNil(t.observe(work, at: at(3)))
    XCTAssertEqual(t.status.phase, .connecting(since: at(0), heard: at(0)))
    XCTAssertEqual(t.advance(to: at(3.4)), .connected)
    XCTAssertEqual(t.status.phase, .connected(since: at(3)))
    XCTAssertEqual(t.status.name, "Work VPN", "the sender's name stays")
    XCTAssertEqual(t.status.address, "10.8.0.6")
  }

  func testARepeatedConnectingIsOneMoment() {
    var t = idle()
    _ = t.receive(VPNReport(state: .connecting), at: at(0))
    XCTAssertNil(t.receive(VPNReport(state: .connecting, name: "Work VPN"), at: at(5)))
    XCTAssertEqual(
      t.status.phase, .connecting(since: at(0), heard: at(5)),
      "the panel still counts from the first report")
    XCTAssertEqual(t.status.name, "Work VPN", "a later name still counts")
  }

  func testTheConnectingLoopStopsAfterAMinute() {
    var t = idle()
    _ = t.receive(VPNReport(state: .connecting), at: at(0))
    XCTAssertEqual(t.nextWake(after: at(0)), at(60))
    XCTAssertEqual(
      VPNEar.look(t.status, mode: .normal, at: at(60)), .connecting(looping: false))
    XCTAssertEqual(t.nextWake(after: at(60)), at(180), "then the connect is given up")
    XCTAssertEqual(t.status.phase, .connecting(since: at(0), heard: at(0)))
  }

  /// A slow connect that keeps reporting (a login prompt) keeps the loop going: its rest and
  /// its end count from the latest report.
  func testEveryConnectingReportIsNews() {
    var t = idle()
    _ = t.receive(VPNReport(state: .connecting), at: at(0))
    XCTAssertNil(t.receive(VPNReport(state: .connecting), at: at(50)))
    XCTAssertEqual(t.nextWake(after: at(50)), at(110))
    XCTAssertEqual(VPNEar.look(t.status, mode: .normal, at: at(100)), .connecting(looping: true))
    XCTAssertEqual(
      VPNFooter.make(t.status, revealed: false, at: at(100), timeZone: utc)?.line,
      "VPN connecting… · 1:40")
    XCTAssertNil(t.advance(to: at(200)))
    XCTAssertEqual(t.status.phase, .connecting(since: at(0), heard: at(50)), "given up at 230")
  }

  /// A connect cancelled without a word (the script or the VPN app died) does not leave the
  /// open lock and a ticking panel line forever.
  func testAForgottenConnectIsGivenUp() {
    var t = idle()
    _ = t.receive(VPNReport(state: .connecting, name: "Work VPN"), at: at(0))
    XCTAssertNil(t.advance(to: at(179)))
    XCTAssertNil(t.advance(to: at(180)), "no moment")
    XCTAssertEqual(t.status.phase, .off)
    XCTAssertNil(t.status.name)
    XCTAssertNil(t.nextWake(after: at(180)))
  }

  /// A connect reported while a tunnel stays up ends on the steady lock when nothing more is
  /// heard.
  func testAForgottenConnectWithATunnelUpIsConnectedAgain() {
    var t = connected()
    XCTAssertEqual(t.receive(VPNReport(state: .connecting), at: at(10)), .connecting)
    XCTAssertNil(t.advance(to: at(190)))
    XCTAssertEqual(t.status.phase, .connected(since: at(190)))
  }

  /// A connect reported while a tunnel is up: a new address on it is that connect arriving.
  func testANewAddressWhileConnectingIsTheConnectArriving() {
    var t = connected()
    _ = t.receive(VPNReport(state: .connecting), at: at(10))
    XCTAssertNil(t.observe(work, at: at(12)), "the same tunnel and address: still connecting")
    XCTAssertEqual(t.status.phase, .connecting(since: at(10), heard: at(10)))
    XCTAssertNil(t.observe(VPNTunnel(interface: "utun4", address: "10.8.0.9"), at: at(15)))
    XCTAssertEqual(t.advance(to: at(15.4)), .connected)
    XCTAssertEqual(t.status.phase, .connected(since: at(15)))
  }

  /// The sender says connected and the watcher sees no tunnel: the sender is trusted until the
  /// watcher reports a change.
  func testSenderConnectedIsTrustedUntilTheWatcherChanges() {
    var t = idle()
    XCTAssertEqual(t.receive(VPNReport(state: .connected), at: at(0)), .connected)
    XCTAssertEqual(t.status.phase, .connected(since: at(0)))
    XCTAssertNil(t.status.address)
    XCTAssertNil(t.observe(nil, at: at(5)), "an event with no change for the tunnel")
    XCTAssertNil(t.advance(to: at(30)))
    XCTAssertEqual(t.status.phase, .connected(since: at(0)))
    XCTAssertNil(t.observe(work, at: at(40)), "already connected: no second click")
    XCTAssertNil(t.advance(to: at(41)))
    XCTAssertEqual(t.status.phase, .connected(since: at(0)))
    XCTAssertEqual(t.status.address, "10.8.0.6")
    XCTAssertNil(t.observe(nil, at: at(50)))
    XCTAssertEqual(t.advance(to: at(52)), .dropped, "the watcher's own change counts again")
  }

  /// The sender's "disconnected" is trusted for the dropped linger; a tunnel the interfaces
  /// still see (another VPN) then brings the steady lock back, with no moment.
  func testSenderDisconnectedIsTrustedWhileTheTunnelLingers() {
    var t = connected()
    XCTAssertEqual(t.receive(VPNReport(state: .disconnected), at: at(10)), .dropped)
    XCTAssertNil(t.observe(work, at: at(11)), "the same tunnel again is no change")
    XCTAssertNil(t.advance(to: at(20)))
    XCTAssertEqual(t.status.phase, .dropped(at: at(10), noticed: at(10)))
    XCTAssertNil(t.advance(to: at(610)), "no moment")
    XCTAssertEqual(t.status.phase, .connected(since: at(610)))
    XCTAssertEqual(VPNEar.look(t.status, mode: .quiet, at: at(611)), .locked)
  }

  /// A "disconnected" that lands inside the connect debounce: the tunnel is still up, so the
  /// lock follows it.
  func testADisconnectThatRacesTheDebounceFollowsTheTunnel() {
    var t = idle()
    _ = t.observe(work, at: at(0))
    XCTAssertNil(t.receive(VPNReport(state: .disconnected), at: at(0.2)))
    XCTAssertEqual(t.status.phase, .connected(since: at(0.2)))
    XCTAssertNil(t.advance(to: at(1)), "no click")
  }

  func testDisconnectedAfterAFailureWithATunnelUpIsConnected() {
    var t = connected()
    _ = t.receive(VPNReport(state: .failed, reason: "timeout"), at: at(10))
    XCTAssertNil(t.receive(VPNReport(state: .disconnected), at: at(15)))
    XCTAssertEqual(t.status.phase, .connected(since: at(15)))
  }

  func testSenderConnectedCancelsAPendingConnect() {
    var t = idle()
    _ = t.observe(work, at: at(0))
    XCTAssertEqual(t.receive(VPNReport(state: .connected), at: at(0.1)), .connected)
    XCTAssertEqual(t.status.phase, .connected(since: at(0.1)))
    XCTAssertNil(t.advance(to: at(1)), "one click, not two")
  }

  func testARepeatedConnectedIsOneMoment() {
    var t = connected()
    XCTAssertNil(t.receive(VPNReport(state: .connected, name: "Work VPN"), at: at(5)))
    XCTAssertEqual(t.status.phase, .connected(since: at(0)))
    XCTAssertEqual(t.status.name, "Work VPN")
  }

  func testFailedCarriesItsReasonUntilSeen() {
    var t = idle()
    _ = t.receive(VPNReport(state: .connecting, name: "Work VPN"), at: at(0))
    XCTAssertEqual(
      t.receive(VPNReport(state: .failed, reason: "login rejected"), at: at(4)),
      .failed(reason: "login rejected"))
    XCTAssertEqual(t.status.phase, .failed(at: at(4), reason: "login rejected"))
    XCTAssertFalse(t.status.failedSeen)
    XCTAssertEqual(t.status.name, "Work VPN")
    t.markSeen()
    XCTAssertTrue(t.status.failedSeen)
    XCTAssertEqual(t.status.phase, .failed(at: at(4), reason: "login rejected"), "the panel keeps it")
    XCTAssertNil(t.nextWake(after: at(4)))
  }

  func testAFailureWithoutAReason() {
    var t = idle()
    XCTAssertEqual(t.receive(VPNReport(state: .failed), at: at(0)), .failed(reason: nil))
    XCTAssertEqual(t.status.phase, .failed(at: at(0), reason: nil))
  }

  func testANewFailureIsUnseenAgain() {
    var t = idle()
    _ = t.receive(VPNReport(state: .failed, reason: "timeout"), at: at(0))
    t.markSeen()
    XCTAssertEqual(
      t.receive(VPNReport(state: .failed, reason: "login rejected"), at: at(9)),
      .failed(reason: "login rejected"))
    XCTAssertFalse(t.status.failedSeen)
  }

  func testTheNextEventClearsAFailure() {
    var t = idle()
    _ = t.receive(VPNReport(state: .failed, reason: "timeout"), at: at(0))
    XCTAssertEqual(t.receive(VPNReport(state: .connecting), at: at(5)), .connecting)
    XCTAssertEqual(t.status.phase, .connecting(since: at(5), heard: at(5)))
  }

  func testATunnelAfterAFailureConnects() {
    var t = idle()
    _ = t.receive(VPNReport(state: .failed, reason: "timeout"), at: at(0))
    XCTAssertNil(t.observe(work, at: at(5)))
    XCTAssertEqual(t.advance(to: at(5.4)), .connected)
    XCTAssertEqual(t.status.phase, .connected(since: at(5)))
  }

  func testDisconnectedAfterAFailureIsOffWithoutAMoment() {
    var t = idle()
    _ = t.receive(VPNReport(state: .failed, reason: "timeout"), at: at(0))
    XCTAssertNil(t.receive(VPNReport(state: .disconnected), at: at(5)))
    XCTAssertEqual(t.status.phase, .off)
  }

  /// A connect that never got up and is called off: it just ends, with no "dropped" moment
  /// and no "dropped at" line for a VPN that was never up.
  func testDisconnectedEndsAConnectThatNeverGotUp() {
    var t = idle()
    _ = t.receive(VPNReport(state: .connecting, name: "Work VPN"), at: at(0))
    XCTAssertNil(t.receive(VPNReport(state: .disconnected), at: at(5)))
    XCTAssertEqual(t.status.phase, .off)
    XCTAssertNil(t.status.name)
  }

  /// A reconnect of a VPN that was up, then called off: that is a drop.
  func testDisconnectedDuringAReconnectIsADrop() {
    var t = connected()
    _ = t.receive(VPNReport(state: .connecting), at: at(10))
    XCTAssertEqual(t.receive(VPNReport(state: .disconnected), at: at(15)), .dropped)
    XCTAssertEqual(t.status.phase, .dropped(at: at(15), noticed: at(15)))
  }

  func testDisconnectedWhenOffIsNothing() {
    var t = idle()
    XCTAssertNil(t.receive(VPNReport(state: .disconnected), at: at(0)))
    XCTAssertEqual(t.status.phase, .off)
  }

  func testFailedWhileConnected() {
    var t = connected()
    XCTAssertEqual(
      t.receive(VPNReport(state: .failed, reason: "re-auth failed"), at: at(30)),
      .failed(reason: "re-auth failed"))
    XCTAssertEqual(t.status.phase, .failed(at: at(30), reason: "re-auth failed"))
  }

  func testConnectingWhileADropWaitsIsConnecting() {
    var t = connected()
    _ = t.observe(nil, at: at(10))
    XCTAssertEqual(t.receive(VPNReport(state: .connecting), at: at(10.5)), .connecting)
    XCTAssertNil(t.advance(to: at(15)), "the reconnect replaces the drop")
    XCTAssertEqual(t.status.phase, .connecting(since: at(10.5), heard: at(10.5)))
  }

  /// A call that comes late commits what was due first, and returns the newest moment.
  func testALateCallCommitsWhatWasDueFirst() {
    var t = idle()
    _ = t.observe(work, at: at(0))
    XCTAssertEqual(t.observe(nil, at: at(1)), .connected, "the connect was due at 0.4 s")
    XCTAssertEqual(t.status.phase, .connected(since: at(0)))
    XCTAssertEqual(t.advance(to: at(3)), .dropped, "and the drop at 1 + 2 s")
    XCTAssertEqual(t.status.phase, .dropped(at: at(1), noticed: at(3)))
  }

  func testNamePriority() {
    // The interface alone.
    var t = VPNTracker()
    _ = t.observe(work, at: at(0))
    XCTAssertEqual(t.status.name, "utun4")
    // The network service's name beats the interface.
    var s = VPNTracker()
    _ = s.observe(VPNTunnel(interface: "utun4", address: "10.8.0.6", serviceName: "Corp Tunnel"), at: at(0))
    XCTAssertEqual(s.status.name, "Corp Tunnel")
    // The sender's name beats both.
    _ = s.receive(VPNReport(state: .connected, name: "Work VPN"), at: at(1))
    XCTAssertEqual(s.status.name, "Work VPN")
    // Nothing known: no name.
    XCTAssertNil(idle().status.name)
  }

  func testTheSendersNameIsForgottenWhenOff() {
    var t = connected()
    _ = t.receive(VPNReport(state: .disconnected, name: "Work VPN"), at: at(10))
    XCTAssertEqual(t.status.name, "Work VPN")
    _ = t.observe(nil, at: at(20))
    _ = t.advance(to: at(610))
    XCTAssertEqual(t.status.phase, .off)
    _ = t.observe(VPNTunnel(interface: "utun9", address: "100.64.0.3"), at: at(700))
    XCTAssertEqual(t.advance(to: at(701)), .connected)
    XCTAssertEqual(t.status.name, "utun9", "another VPN later is not called Work VPN")
  }

  /// Another VPN that comes up inside the dropped linger is not called by the old name.
  func testTheSendersNameDoesNotLabelTheNextTunnel() {
    var t = idle()
    _ = t.receive(VPNReport(state: .connected, name: "Work VPN"), at: at(0))
    _ = t.receive(VPNReport(state: .disconnected), at: at(10))
    _ = t.observe(VPNTunnel(interface: "utun9", address: "100.64.0.3"), at: at(20))
    XCTAssertEqual(t.advance(to: at(21)), .connected)
    XCTAssertEqual(t.status.name, "utun9")
  }

  /// A failure has no expiry; its name must not stick to a tunnel no connect announced.
  func testAFailedConnectsNameDoesNotLabelTheNextTunnel() {
    var t = idle()
    _ = t.receive(VPNReport(state: .failed, name: "Work VPN", reason: "timeout"), at: at(0))
    _ = t.observe(VPNTunnel(interface: "utun9", address: "100.64.0.3"), at: at(900))
    XCTAssertEqual(t.advance(to: at(901)), .connected)
    XCTAssertEqual(t.status.name, "utun9")
  }

  func testAnAddressChangeIsNoMoment() {
    var t = connected()
    XCTAssertNil(t.observe(VPNTunnel(interface: "utun4", address: "10.8.0.7"), at: at(20)))
    XCTAssertNil(t.advance(to: at(30)))
    XCTAssertEqual(t.status.address, "10.8.0.7")
    XCTAssertEqual(t.status.phase, .connected(since: at(0)))
  }
}

// MARK: - What the notch shows

final class VPNEarTests: XCTestCase {
  func testTheSteadyLockShowsInEveryModeLikeSpotifysEars() {
    let up = VPNStatus(phase: .connected(since: at(0)), name: "utun4", address: "10.8.0.6")
    for mode in AlertMode.allCases {
      XCTAssertEqual(VPNEar.look(up, mode: mode, at: at(5)), .locked, mode.rawValue)
    }
  }

  func testNoEarWhenOff() {
    for mode in AlertMode.allCases {
      XCTAssertNil(VPNEar.look(VPNStatus(), mode: mode, at: at(0)), mode.rawValue)
    }
  }

  func testConnectingLoopsInNormalOnlyAndStopsAfterAMinute() {
    let s = VPNStatus(phase: .connecting(since: at(0), heard: at(0)))
    XCTAssertEqual(VPNEar.look(s, mode: .normal, at: at(59)), .connecting(looping: true))
    XCTAssertEqual(VPNEar.look(s, mode: .normal, at: at(60)), .connecting(looping: false))
    XCTAssertNil(VPNEar.look(s, mode: .quiet, at: at(1)))
    XCTAssertNil(VPNEar.look(s, mode: .meeting, at: at(1)))
  }

  func testDroppedHoldsThreeSecondsInNormalOnly() {
    let s = VPNStatus(phase: .dropped(at: at(-2), noticed: at(0)))
    XCTAssertEqual(VPNEar.look(s, mode: .normal, at: at(2.9)), .dropped)
    XCTAssertNil(VPNEar.look(s, mode: .normal, at: at(3)))
    XCTAssertNil(VPNEar.look(s, mode: .quiet, at: at(1)))
    XCTAssertNil(VPNEar.look(s, mode: .meeting, at: at(1)))
  }

  func testTheRedLockLingersUntilSeenInNormalOnly() {
    var s = VPNStatus(phase: .failed(at: at(0), reason: "login rejected"))
    XCTAssertEqual(VPNEar.look(s, mode: .normal, at: at(3600)), .alert)
    XCTAssertNil(VPNEar.look(s, mode: .quiet, at: at(1)))
    XCTAssertNil(VPNEar.look(s, mode: .meeting, at: at(1)))
    s.failedSeen = true
    XCTAssertNil(VPNEar.look(s, mode: .normal, at: at(1)))
  }

  /// A failure or a connect while the interfaces still see a tunnel: the steady lock shows
  /// wherever the moment's look does not.
  func testATunnelStillUpKeepsTheSteadyLock() {
    var failed = VPNStatus(
      phase: .failed(at: at(0), reason: "re-auth failed"), interface: "utun4")
    XCTAssertEqual(VPNEar.look(failed, mode: .normal, at: at(1)), .alert)
    XCTAssertEqual(VPNEar.look(failed, mode: .quiet, at: at(1)), .locked)
    failed.failedSeen = true
    XCTAssertEqual(VPNEar.look(failed, mode: .normal, at: at(1)), .locked)
    let connecting = VPNStatus(phase: .connecting(since: at(0), heard: at(0)), interface: "utun4")
    XCTAssertEqual(VPNEar.look(connecting, mode: .normal, at: at(1)), .connecting(looping: true))
    XCTAssertEqual(VPNEar.look(connecting, mode: .meeting, at: at(1)), .locked)
  }
}

final class VPNMomentTests: XCTestCase {
  func testMomentsPlayInNormalOnly() {
    let all: [VPNMoment] = [.connecting, .connected, .dropped, .failed(reason: "x")]
    for moment in all {
      XCTAssertTrue(moment.plays(in: .normal), "\(moment)")
      XCTAssertFalse(moment.plays(in: .quiet), "\(moment)")
      XCTAssertFalse(moment.plays(in: .meeting), "\(moment)")
    }
  }

  func testAFailureMakesAWingNote() throws {
    let note = try XCTUnwrap(VPNMoment.failed(reason: "login rejected").note(at: at(0)))
    XCTAssertEqual(note.source, .vpn)
    XCTAssertEqual(note.title, "VPN didn't connect")
    XCTAssertEqual(note.subtitle, "login rejected")
    XCTAssertEqual(note.id, "vpn:failed:\(Int(at(0).timeIntervalSince1970))")
    XCTAssertEqual(note.validUntil, at(60))
    XCTAssertNil(note.digits)
  }

  func testAFailureWithoutAReasonSaysSo() throws {
    let note = try XCTUnwrap(VPNMoment.failed(reason: nil).note(at: at(0)))
    XCTAssertEqual(note.subtitle, "no reason given", "never the VPN's name: that shows only on click")
  }

  func testOtherMomentsMakeNoNote() {
    XCTAssertNil(VPNMoment.connecting.note(at: at(0)))
    XCTAssertNil(VPNMoment.connected.note(at: at(0)))
    XCTAssertNil(VPNMoment.dropped.note(at: at(0)))
  }
}

final class VPNFooterTests: XCTestCase {
  private let up = VPNStatus(
    phase: .connected(since: at(0)), name: "Work VPN", address: "10.8.0.6", interface: "utun4")

  func testClock() {
    XCTAssertEqual(VPNFooter.clock(at(0), timeZone: utc), "09:41")
    XCTAssertEqual(VPNFooter.clock(at(-9 * 3600 - 41 * 60 + 5), timeZone: utc), "00:00")
    XCTAssertEqual(VPNFooter.clock(at(14 * 3600), timeZone: utc), "23:41", "24 h")
    XCTAssertEqual(
      VPNFooter.clock(at(0), timeZone: TimeZone(secondsFromGMT: 3 * 3600)!), "12:41")
  }

  func testConnectedSaysOnlyVPNUntilRevealed() throws {
    let plain = try XCTUnwrap(VPNFooter.make(up, revealed: false, at: at(30), timeZone: utc))
    XCTAssertEqual(plain.tone, .connected)
    XCTAssertEqual(plain.lead, "VPN connected")
    XCTAssertEqual(plain.details, ["since 09:41"])
    XCTAssertEqual(plain.line, "VPN connected · since 09:41")
    let shown = try XCTUnwrap(VPNFooter.make(up, revealed: true, at: at(30), timeZone: utc))
    XCTAssertEqual(shown.line, "VPN connected · since 09:41 · Work VPN · 10.8.0.6")
  }

  func testRevealedLeavesOutWhatIsUnknown() throws {
    var s = up
    s.address = nil
    XCTAssertEqual(
      VPNFooter.make(s, revealed: true, at: at(30), timeZone: utc)?.line,
      "VPN connected · since 09:41 · Work VPN")
    s.name = nil
    XCTAssertEqual(
      VPNFooter.make(s, revealed: true, at: at(30), timeZone: utc)?.line,
      "VPN connected · since 09:41")
  }

  func testConnectingCountsUp() throws {
    let s = VPNStatus(phase: .connecting(since: at(0), heard: at(0)), name: "Work VPN")
    let f = try XCTUnwrap(VPNFooter.make(s, revealed: false, at: at(12), timeZone: utc))
    XCTAssertEqual(f.tone, .connecting)
    XCTAssertEqual(f.line, "VPN connecting… · 0:12")
    XCTAssertEqual(
      VPNFooter.make(s, revealed: true, at: at(75), timeZone: utc)?.line,
      "VPN connecting… · 1:15 · Work VPN")
  }

  func testFailedShowsTheReason() throws {
    let s = VPNStatus(phase: .failed(at: at(0), reason: "login rejected"), name: "Work VPN")
    let f = try XCTUnwrap(VPNFooter.make(s, revealed: false, at: at(5), timeZone: utc))
    XCTAssertEqual(f.tone, .failed)
    XCTAssertEqual(f.lead, "VPN didn't connect")
    XCTAssertEqual(f.line, "VPN didn't connect · login rejected · 09:41")
    XCTAssertEqual(
      VPNFooter.make(s, revealed: true, at: at(5), timeZone: utc)?.line,
      "VPN didn't connect · login rejected · 09:41 · Work VPN")
    let noReason = VPNStatus(phase: .failed(at: at(0), reason: nil))
    XCTAssertEqual(
      VPNFooter.make(noReason, revealed: false, at: at(5), timeZone: utc)?.line,
      "VPN didn't connect · 09:41")
  }

  func testDroppedShowsForTenMinutes() throws {
    let s = VPNStatus(phase: .dropped(at: at(0), noticed: at(0)), name: "Work VPN")
    let f = try XCTUnwrap(VPNFooter.make(s, revealed: false, at: at(5), timeZone: utc))
    XCTAssertEqual(f.tone, .dropped)
    XCTAssertEqual(f.line, "VPN dropped at 09:41")
    XCTAssertEqual(
      VPNFooter.make(s, revealed: true, at: at(5), timeZone: utc)?.line,
      "VPN dropped at 09:41 · Work VPN")
    XCTAssertNotNil(VPNFooter.make(s, revealed: false, at: at(599), timeZone: utc))
    XCTAssertNil(VPNFooter.make(s, revealed: false, at: at(600), timeZone: utc))
    // Noticed after the flap window: the time is the drop's, the ten minutes count from then.
    let late = VPNStatus(phase: .dropped(at: at(0), noticed: at(2)))
    XCTAssertEqual(
      VPNFooter.make(late, revealed: false, at: at(601), timeZone: utc)?.line,
      "VPN dropped at 09:41")
    XCTAssertNil(VPNFooter.make(late, revealed: false, at: at(602), timeZone: utc))
  }

  func testNoFooterWhenOff() {
    XCTAssertNil(VPNFooter.make(VPNStatus(), revealed: true, at: at(0), timeZone: utc))
  }
}
