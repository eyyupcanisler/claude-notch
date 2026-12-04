import ClaudeNotchCore
import Foundation
import XCTest

/// What a fake app answered and received on its socket.
private final class FakeApp: @unchecked Sendable {
  private let lock = NSLock()
  private var received: [HTTPRequest] = []
  let status: Int

  init(status: Int) {
    self.status = status
  }

  func add(_ r: HTTPRequest) {
    lock.lock()
    received.append(r)
    lock.unlock()
  }

  var requests: [HTTPRequest] {
    lock.lock()
    defer { lock.unlock() }
    return received
  }
}

/// hooks/claude-notch-vpn.sh <state> [name] [reason]: posts one report to the app's socket and
/// exits 0 only when the app took it (1: not taken, 2: bad arguments), so a caller can fall back
/// to its own banner. Run against a real `SocketServer` on a scratch socket, with HOME pointing
/// at a scratch folder so the real app is never reached.
final class VPNSenderScriptTests: XCTestCase {
  private let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  private var scratch: URL!
  private var socketPath: String!
  private var server: SocketServer?

  private var script: String { root.appendingPathComponent("hooks/claude-notch-vpn.sh").path }

  override func setUpWithError() throws {
    // Short: a Unix socket path must stay under 104 bytes.
    scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("cnvpn-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    socketPath = scratch.appendingPathComponent("s.sock").path
  }

  override func tearDownWithError() throws {
    server?.stop()
    server = nil
    try? FileManager.default.removeItem(at: scratch)
  }

  private func startApp(answering status: Int) throws -> FakeApp {
    let app = FakeApp(status: status)
    let s = SocketServer(path: socketPath) { request, responder in
      app.add(request)
      responder.respond(status: app.status)
    }
    try s.start()
    server = s
    return app
  }

  private func send(_ args: [String], socket: String? = nil) throws -> (
    code: Int32, stdout: String
  ) {
    let run = try send(
      args,
      environment: [
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": scratch.path,
        "CLAUDE_NOTCH_SOCK": socket ?? socketPath,
      ])
    return (run.code, run.stdout)
  }

  /// The script run with exactly `environment`, its stdout and stderr.
  private func send(_ args: [String], environment: [String: String]) throws -> (
    code: Int32, stdout: String, stderr: String
  ) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/bash")
    p.arguments = [script] + args
    p.currentDirectoryURL = scratch
    p.environment = environment
    let out = Pipe()
    let err = Pipe()
    p.standardOutput = out
    p.standardError = err
    p.standardInput = FileHandle.nullDevice
    try p.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    let errData = err.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (
      p.terminationStatus, String(decoding: data, as: UTF8.self),
      String(decoding: errData, as: UTF8.self)
    )
  }

  private func body(_ r: HTTPRequest?) throws -> [String: Any] {
    let r = try XCTUnwrap(r)
    return try XCTUnwrap(JSONSerialization.jsonObject(with: r.body) as? [String: Any])
  }

  func testTheScriptShipsExecutable() {
    XCTAssertTrue(FileManager.default.isExecutableFile(atPath: script))
  }

  func testAnAcceptedReportExitsZero() throws {
    let app = try startApp(answering: 200)
    let run = try send(["connected", "Work VPN"])
    XCTAssertEqual(run.code, 0)
    XCTAssertEqual(run.stdout, "", "the sender prints nothing")
    XCTAssertEqual(app.requests.count, 1)
    let r = app.requests.first
    XCTAssertEqual(r?.method, "POST")
    XCTAssertEqual(r?.path, "/vpn")
    let json = try body(r)
    XCTAssertEqual(json["state"] as? String, "connected")
    XCTAssertEqual(json["name"] as? String, "Work VPN")
    XCTAssertNil(json["reason"])
  }

  func testEveryStateAndAReason() throws {
    let app = try startApp(answering: 200)
    for state in ["connecting", "connected", "failed", "disconnected"] {
      XCTAssertEqual(try send([state]).code, 0, state)
    }
    XCTAssertEqual(try send(["failed", "Work VPN", "login rejected"]).code, 0)
    XCTAssertEqual(app.requests.count, 5)
    let last = try body(app.requests.last)
    XCTAssertEqual(last["reason"] as? String, "login rejected")
    // Whatever the script sends, the app's own parser takes it.
    for r in app.requests {
      XCTAssertNotNil(VPNReport.parse(r.body), String(decoding: r.body, as: UTF8.self))
    }
  }

  func testARefusedReportExitsOne() throws {
    let app = try startApp(answering: 503)
    XCTAssertEqual(try send(["connected"]).code, 1, "the VPN module is off: fall back")
    XCTAssertEqual(app.requests.count, 1)
  }

  func testABadRequestExitsOne() throws {
    _ = try startApp(answering: 400)
    XCTAssertEqual(try send(["connected"]).code, 1)
  }

  func testNoSocketExitsOne() throws {
    XCTAssertEqual(try send(["connected"], socket: scratch.appendingPathComponent("none.sock").path).code, 1)
  }

  func testAPlainFileInsteadOfASocketExitsOne() throws {
    let path = scratch.appendingPathComponent("file.sock").path
    FileManager.default.createFile(atPath: path, contents: Data())
    XCTAssertEqual(try send(["connected"], socket: path).code, 1)
  }

  /// A socket file left behind by an app that quit: nothing listens.
  func testAStaleSocketExitsOne() throws {
    let fd = try boundSocketWithoutListener(at: socketPath)
    defer {
      close(fd)
      unlink(socketPath)
    }
    XCTAssertEqual(try send(["connected"]).code, 1)
  }

  func testBadArgumentsExitTwoAndSendNothing() throws {
    let app = try startApp(answering: 200)
    XCTAssertEqual(try send([]).code, 2)
    XCTAssertEqual(try send(["up"]).code, 2)
    XCTAssertEqual(try send(["Connected"]).code, 2)
    XCTAssertEqual(try send(["connected", "a", "b", "c"]).code, 2)
    XCTAssertEqual(app.requests.count, 0)
  }

  /// A launchd job or a cleaned environment may have no HOME: the exit codes still say what
  /// happened, and nothing is printed.
  func testWithoutHOMEItStillPrintsNothingAndExitsByTheRules() throws {
    let bare = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
    let bad = try send(["bogus"], environment: bare)
    XCTAssertEqual(bad.code, 2, "bad arguments")
    XCTAssertEqual(bad.stdout + bad.stderr, "")
    let good = try send(["connected"], environment: bare)
    XCTAssertEqual(good.code, 1, "no socket to reach: not delivered")
    XCTAssertEqual(good.stdout + good.stderr, "")
    let app = try startApp(answering: 200)
    let sent = try send(["connected"], environment: bare.merging(["CLAUDE_NOTCH_SOCK": socketPath]) { $1 })
    XCTAssertEqual(sent.code, 0, "the socket named directly needs no HOME")
    XCTAssertEqual(app.requests.count, 1)
  }

  /// Arguments are data: never evaluated, sent as exact JSON strings.
  func testArgumentsAreNeverEvaluated() throws {
    let app = try startApp(answering: 200)
    let name = "$(touch pwned)"
    let reason = "`touch pwned2`; \"q\" \\ end"
    XCTAssertEqual(try send(["failed", name, reason]).code, 0)
    let json = try body(app.requests.first)
    XCTAssertEqual(json["name"] as? String, name)
    XCTAssertEqual(json["reason"] as? String, reason)
    XCTAssertFalse(FileManager.default.fileExists(atPath: scratch.appendingPathComponent("pwned").path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: scratch.appendingPathComponent("pwned2").path))
  }

  /// The script cuts the name to 40 and the reason to 80 characters and turns control
  /// characters into spaces, so a long or odd value from a caller is never refused.
  func testLongAndControlValuesAreTrimmedBeforeSending() throws {
    let app = try startApp(answering: 200)
    XCTAssertEqual(
      try send(["failed", String(repeating: "a", count: 60), String(repeating: "b", count: 100)]).code, 0)
    XCTAssertEqual(try send(["failed", "Work\tVPN", "line1\nline2\u{1B}"]).code, 0)
    XCTAssertEqual(app.requests.count, 2)
    let long = try body(app.requests.first)
    XCTAssertEqual(long["name"] as? String, String(repeating: "a", count: 40))
    XCTAssertEqual(long["reason"] as? String, String(repeating: "b", count: 80))
    let odd = try body(app.requests.last)
    for value in [odd["name"] as? String, odd["reason"] as? String] {
      let v = try XCTUnwrap(value)
      XCTAssertFalse(v.unicodeScalars.contains { $0.properties.generalCategory == .control }, v)
    }
    XCTAssertEqual(VPNText.clean(odd["name"] as? String ?? ""), "Work VPN")
  }

  /// The sender travels inside the app (install.sh's own tests: `VPNSenderInstallTests`).
  func testItIsBundled() throws {
    let build = try String(
      contentsOf: root.appendingPathComponent("scripts/build-app.sh"), encoding: .utf8)
    XCTAssertTrue(build.contains("hooks/claude-notch-vpn.sh"), "build-app.sh copies it into Resources")
  }

  // MARK: - Helpers

  /// A Unix socket bound at `path` that never listens: a connect is refused.
  private func boundSocketWithoutListener(at path: String) throws -> Int32 {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    XCTAssertGreaterThanOrEqual(fd, 0)
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    XCTAssertLessThan(bytes.count, MemoryLayout.size(ofValue: addr.sun_path))
    withUnsafeMutableBytes(of: &addr.sun_path) { buffer in
      for (i, b) in bytes.enumerated() { buffer[i] = b }
    }
    let size = socklen_t(MemoryLayout<sockaddr_un>.size)
    let result = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, size) }
    }
    XCTAssertEqual(result, 0, "bind")
    return fd
  }
}

/// install.sh puts the sender in Application Support with the app, hooks or not, executable,
/// and `--uninstall` removes it. Run on a fake signed app (`/usr/bin/true` as its binary, the
/// repo's scripts as its resources) in a scratch HOME, with the installer's test switch: no app
/// is started or stopped, no defaults are written.
final class VPNSenderInstallTests: XCTestCase {
  private let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  private var scratch: URL!
  private var home: URL { scratch.appendingPathComponent("home", isDirectory: true) }
  private var sender: URL {
    home.appendingPathComponent("Library/Application Support/ClaudeNotch/claude-notch-vpn.sh")
  }

  override func setUpWithError() throws {
    scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("cnvpn-install-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: scratch)
  }

  func testInstalledWithoutTheHooksExecutableAndRemovedOnUninstall() throws {
    let zip = try fakeRelease()
    let install = try run(
      [root.appendingPathComponent("install.sh").path, "--no-hooks", "--no-statusline", "--no-login"],
      extra: ["CLAUDE_NOTCH_ZIP_URL": zip.absoluteString])
    XCTAssertEqual(install.code, 0, install.output)
    XCTAssertTrue(FileManager.default.fileExists(atPath: sender.path), install.output)
    let mode = try FileManager.default.attributesOfItem(atPath: sender.path)[.posixPermissions] as? Int
    XCTAssertEqual(mode, 0o755)
    XCTAssertEqual(
      try Data(contentsOf: sender),
      try Data(contentsOf: root.appendingPathComponent("hooks/claude-notch-vpn.sh")))
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: home.appendingPathComponent(
          "Library/Application Support/ClaudeNotch/claude-notch-hook.sh").path),
      "--no-hooks: no hook bridge")

    let uninstall = try run([root.appendingPathComponent("install.sh").path, "--uninstall"])
    XCTAssertEqual(uninstall.code, 0, uninstall.output)
    XCTAssertFalse(FileManager.default.fileExists(atPath: sender.path), "it leaves with the app")
  }

  // MARK: - Helpers

  /// A zip of an ad-hoc signed ClaudeNotch.app that the installer verifies and copies.
  private func fakeRelease() throws -> URL {
    let build = scratch.appendingPathComponent("build", isDirectory: true)
    let app = build.appendingPathComponent("ClaudeNotch.app", isDirectory: true)
    let fm = FileManager.default
    let macOS = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
    let resources = app.appendingPathComponent("Contents/Resources", isDirectory: true)
    try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
    try fm.createDirectory(at: resources, withIntermediateDirectories: true)
    try fm.copyItem(
      at: URL(fileURLWithPath: "/usr/bin/true"), to: macOS.appendingPathComponent("ClaudeNotch"))
    try Data(
      """
      <?xml version="1.0" encoding="UTF-8"?>
      <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
      <plist version="1.0"><dict>
      <key>CFBundleExecutable</key><string>ClaudeNotch</string>
      <key>CFBundleIdentifier</key><string>test.claudenotch.fake</string>
      <key>CFBundlePackageType</key><string>APPL</string>
      </dict></plist>
      """.utf8
    ).write(to: app.appendingPathComponent("Contents/Info.plist"))
    for file in [
      "hooks/claude-notch-vpn.sh", "hooks/claude-notch-hook.sh", "scripts/install-hooks.sh",
      "scripts/install-statusline.sh",
    ] {
      let src = root.appendingPathComponent(file)
      try fm.copyItem(at: src, to: resources.appendingPathComponent(src.lastPathComponent))
    }
    let signed = try run(["/usr/bin/codesign", "-f", "-s", "-", "--deep", app.path], shell: false)
    XCTAssertEqual(signed.code, 0, signed.output)
    let zip = scratch.appendingPathComponent("app.zip")
    let zipped = try run(
      ["/usr/bin/ditto", "-c", "-k", "--keepParent", app.path, zip.path], shell: false)
    XCTAssertEqual(zipped.code, 0, zipped.output)
    return zip
  }

  private func run(_ args: [String], extra: [String: String] = [:], shell: Bool = true) throws
    -> (code: Int32, output: String)
  {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: shell ? "/bin/bash" : args[0])
    p.arguments = shell ? args : Array(args.dropFirst())
    p.currentDirectoryURL = scratch
    p.environment = [
      "HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "CLAUDE_NOTCH_LANG": "en",
      "CLAUDE_NOTCH_INSTALL_TEST": "1", "TMPDIR": scratch.path,
    ].merging(extra) { $1 }
    let out = Pipe()
    p.standardOutput = out
    p.standardError = out
    p.standardInput = FileHandle.nullDevice
    try p.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
  }
}

/// Every VPN string has a Turkish translation (LocalizationTests checks the formats and that en
/// and tr have the same keys).
final class VPNStringsTests: XCTestCase {
  static let keys = [
    "VPN",
    "Show which VPN",
    "VPN connected",
    "since %@",
    "VPN connecting…",
    "VPN didn't connect",
    "VPN dropped at %@",
    "no reason given",
    "VPN state beside the notch",
    "A small lock beside the notch while a VPN is connected, and a short look when it connects, drops or fails. Works with any VPN app; nothing is sent over the network. Click the lock in the panel to see which VPN.",
  ]

  func testTurkishAndEnglishHaveTheVPNStrings() throws {
    let folder = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Resources/Localization", isDirectory: true)
    for lang in ["en", "tr"] {
      let data = try Data(
        contentsOf: folder.appendingPathComponent("\(lang).lproj/Localizable.strings"))
      let table = try XCTUnwrap(
        try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
      for key in Self.keys {
        XCTAssertNotNil(table[key], "\(lang): \(key)")
      }
    }
  }
}
