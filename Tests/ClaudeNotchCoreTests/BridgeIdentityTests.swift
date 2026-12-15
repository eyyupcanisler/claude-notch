import Foundation
import XCTest

/// The hook bridge (hooks/claude-notch-hook.sh) names the chat's tty and pid by walking up from
/// the hook to the claude process. Run against a fake `ps` (a made-up process table) and a fake
/// `curl` (records the headers it was given), so no real process or socket is involved.
final class BridgeIdentityTests: XCTestCase {
  private var dir: URL!
  private var socketFD: Int32 = -1

  override func setUpWithError() throws {
    dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("cn-bridge-\(UUID().uuidString.prefix(8))")
    let bin = dir.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    try write(
      """
      #!/bin/bash
      # Answers `ps -o tty=,ppid=,comm= -p <pid>` from the table: lines of "pid|tty ppid comm".
      # `ps -ww -o args= -p <pid>` (a command line) comes from the args table, "pid|args".
      pid="${@: -1}"
      table="$FAKE_PS"
      case " $* " in *" args= "*) table="$FAKE_PS_ARGS" ;; esac
      while IFS='|' read -r k v; do
        if [ "$k" = "$pid" ]; then printf '%s\\n' "$v"; exit 0; fi
      done < "$table"
      exit 1
      """, to: bin.appendingPathComponent("ps"))
    try write(
      """
      #!/bin/bash
      printf '%s\\n' "$@" > "$CURL_LOG"
      cat > /dev/null
      """, to: bin.appendingPathComponent("curl"))
    // The bridge only runs when the app's socket exists: a bound (not listening) one will do.
    socketFD = try bindSocket(at: dir.appendingPathComponent("s.sock").path)
  }

  override func tearDownWithError() throws {
    if socketFD >= 0 { Darwin.close(socketFD) }
    try? FileManager.default.removeItem(at: dir)
  }

  /// The chat a /restart brings back runs as Claude Code's versioned build, named only by its
  /// version: it is the chat, with its tty and pid (it used to send none, so the notch showed a
  /// second segment for it that could not be opened).
  func testVersionedBuildIsTheChat() throws {
    let me = getpid()
    let h = try headers(table: [
      "\(me)|ttys009 4000 /Users/x/.local/share/claude/versions/2.1.328"
    ])
    XCTAssertTrue(h.contains("X-Claude-TTY: /dev/ttys009"), "\(h)")
    XCTAssertTrue(h.contains("X-Claude-PID: \(me)"), "\(h)")
  }

  /// Behind a shell wrapper too.
  func testVersionedBuildBehindAShell() throws {
    let h = try headers(table: [
      "\(getpid())|?? 5000 /bin/zsh",
      "5000|ttys009 4000 /Users/x/.local/share/claude/versions/2.1.328",
    ])
    XCTAssertTrue(h.contains("X-Claude-TTY: /dev/ttys009"), "\(h)")
    XCTAssertTrue(h.contains("X-Claude-PID: 5000"), "\(h)")
  }

  /// A plain `claude` keeps working as before.
  func testPlainClaude() throws {
    let h = try headers(table: ["\(getpid())|ttys003 4000 /Users/x/.local/bin/claude"])
    XCTAssertTrue(h.contains("X-Claude-TTY: /dev/ttys003"), "\(h)")
  }

  /// No terminal (a background spare, `claude -p` from a tool) or another program: no identity.
  func testNoIdentityWithoutATerminalOrForAnotherProgram() throws {
    for table in [
      ["\(getpid())|?? 4000 /Users/x/.local/share/claude/versions/2.1.328"],
      ["\(getpid())|ttys009 4000 /usr/bin/python3"],
      ["\(getpid())|ttys009 4000 /Users/x/versions/2.1.328"],
    ] {
      let h = try headers(table: table)
      XCTAssertFalse(h.contains { $0.hasPrefix("X-Claude-TTY") }, "\(table): \(h)")
      XCTAssertFalse(h.contains { $0.hasPrefix("X-Claude-PID") }, "\(table): \(h)")
    }
  }

  /// Hooks run through the user's shell: fish (and the other shells) count as wrappers too.
  func testAnyShellIsAWrapper() throws {
    for shell in ["/opt/homebrew/bin/fish", "/bin/ksh", "/bin/tcsh"] {
      let h = try headers(table: [
        "\(getpid())|?? 5000 \(shell)",
        "5000|ttys011 4000 /Users/x/.local/bin/claude",
      ])
      XCTAssertTrue(h.contains("X-Claude-TTY: /dev/ttys011"), "\(shell): \(h)")
    }
  }

  /// Claude Code exports its pid as CLAUDE_PID: that ancestor is the chat whatever its name.
  func testClaudePIDNamesTheChatOnTheWayUp() throws {
    let h = try headers(
      table: [
        "\(getpid())|?? 5000 /bin/sh",
        "5000|ttys012 4000 /Users/x/.bun/bin/bun",
      ], env: ["CLAUDE_PID": "5000"])
    XCTAssertTrue(h.contains("X-Claude-TTY: /dev/ttys012"), "\(h)")
    XCTAssertTrue(h.contains("X-Claude-PID: 5000"), "\(h)")
  }

  /// A CLAUDE_PID that is not on the way up (inherited from an outer session) names nothing.
  func testClaudePIDOffThePathIsIgnored() throws {
    let h = try headers(
      table: [
        "\(getpid())|?? 5000 /bin/sh",
        "5000|ttys012 4000 /Users/x/.bun/bin/bun",
        "7000|ttys001 1 /Users/x/.local/bin/claude",
      ], env: ["CLAUDE_PID": "7000"])
    XCTAssertFalse(h.contains { $0.hasPrefix("X-Claude-TTY") }, "\(h)")
  }

  /// The host app's bundle id goes out as X-Term-Bundle; anything else is not sent.
  func testHostBundleHeader() throws {
    let table = ["\(getpid())|ttys003 4000 /Users/x/.local/bin/claude"]
    let h = try headers(table: table, env: ["__CFBundleIdentifier": "com.googlecode.iterm2"])
    XCTAssertTrue(h.contains("X-Term-Bundle: com.googlecode.iterm2"), "\(h)")
    for bad in ["com.x\"y", "com x", "", ".com.x", "a..b"] {
      let h = try headers(table: table, env: ["__CFBundleIdentifier": bad])
      XCTAssertFalse(h.contains { $0.hasPrefix("X-Term-Bundle") }, "\(bad): \(h)")
    }
  }

  // MARK: - Headless runs started inside a chat

  /// A chat in a terminal (ttys004) runs `claude -p` from its Bash tool (a detached shell):
  /// the run belongs to that chat's turn. On 14 Dec 2026 a chat measured six folders with
  /// `claude -p "Reply with just: ok"`, and the notch played six "done" chimes and showed six
  /// wings for runs that were not chats. Such a run sends nothing, in every mode.
  func testPrintRunInsideAChatSendsNothing() throws {
    let table = [
      "\(getpid())|?? 5000 /bin/zsh",
      "5000|?? 6000 /Users/x/.local/share/claude/versions/2.1.346",
      "6000|?? 7000 /bin/zsh",
      "7000|ttys004 4000 /Users/x/.local/bin/claude",
    ]
    for mode in ["event", "permission", "question"] {
      let sent = try run(
        table: table, args: ["5000|/Users/x/.local/bin/claude -p Reply with just: ok"], mode: mode)
      XCTAssertNil(sent, "\(mode): \(sent ?? [])")
    }
  }

  /// Whatever sits between the run and the chat's shell (a script, `time`, a Python fan-out
  /// of workers, a run inside a run), and in either spelling of print mode.
  func testPrintRunUnderAnythingInsideAChatSendsNothing() throws {
    let chains: [[String]] = [
      ["6000|?? 6100 /usr/bin/time", "6100|?? 7000 /bin/zsh"],
      ["6000|?? 6100 /opt/homebrew/bin/python3.12", "6100|?? 7000 /bin/bash"],
      ["6000|?? 6100 /Users/x/.local/bin/claude", "6100|?? 7000 /bin/zsh"],
    ]
    for chain in chains {
      for args in ["claude -p hi", "claude --model sonnet --print", "claude -p"] {
        let table =
          ["\(getpid())|?? 5000 /bin/sh", "5000|?? 6000 /Users/x/.local/bin/claude"] + chain
          + ["7000|ttys004 4000 /Users/x/.local/share/claude/versions/2.1.346"]
        let sent = try run(table: table, args: ["5000|\(args)"])
        XCTAssertNil(sent, "\(chain) \(args): \(sent ?? [])")
      }
    }
  }

  /// A chat from an npm install runs as `node`: it is the chat above when its command line
  /// names claude (as the first walk takes `node` for the chat itself).
  func testPrintRunInsideAnNpmChatSendsNothing() throws {
    let table = [
      "\(getpid())|?? 5000 /bin/sh",
      "5000|?? 6000 /opt/homebrew/Cellar/node/25.1.0/bin/node",
      "6000|?? 7000 /bin/zsh",
      "7000|ttys004 4000 /opt/homebrew/Cellar/node/25.1.0/bin/node",
    ]
    let npmChat = "7000|node /opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js"
    let sent = try run(
      table: table, args: ["5000|node /opt/homebrew/bin/claude -p hi", npmChat])
    XCTAssertNil(sent, "\(sent ?? [])")
    // Another node program in a terminal is not a chat: the run reports as before.
    let other = try run(
      table: table, args: ["5000|node /opt/homebrew/bin/claude -p hi", "7000|node server.js"])
    XCTAssertNotNil(other)
  }

  /// Only a print-mode run without a terminal, started through a shell of a chat with one, is
  /// left out. Everything else reports as before: a print run with no chat above it (a script
  /// from launchd or cron), a run that is not in print mode (a background session, an
  /// editor's chat), a print-mode chat that a chat in a terminal starts directly, with no
  /// shell (a worker it supervises, such as a remote chat), a run under a chat without a
  /// terminal, and a chat that has its own terminal even when it was opened from inside
  /// another chat.
  func testEveryOtherClaudeStillReports() throws {
    let cases: [(table: [String], args: [String], tty: String?)] = [
      (
        ["\(getpid())|?? 5000 /bin/zsh", "5000|?? 6000 /usr/bin/python3", "6000|?? 1 /sbin/launchd"],
        [], nil
      ),
      (
        ["\(getpid())|?? 5000 /bin/zsh", "5000|?? 6000 /Users/x/.local/bin/claude",
         "6000|?? 1 /sbin/launchd"],
        ["5000|claude -p hi"], nil
      ),
      (
        ["\(getpid())|?? 5000 /bin/zsh", "5000|?? 6000 /Users/x/.local/bin/claude",
         "6000|ttys004 4000 /Users/x/.local/bin/claude"],
        ["5000|claude --resume abc --output-format stream-json"], nil
      ),
      (
        ["\(getpid())|?? 5000 /bin/zsh", "5000|?? 6000 /Users/x/.local/bin/claude",
         "6000|ttys004 4000 /Users/x/.local/bin/claude"],
        ["5000|claude --print --input-format stream-json --output-format stream-json"], nil
      ),
      (
        ["\(getpid())|?? 5000 /bin/zsh", "5000|?? 6000 /Users/x/.local/bin/claude",
         "6000|?? 7000 /bin/zsh", "7000|?? 8000 /Users/x/.local/bin/claude",
         "8000|?? 1 /sbin/launchd"],
        ["5000|claude -p hi"], nil
      ),
      (
        ["\(getpid())|?? 5000 /bin/zsh", "5000|ttys006 6000 /Users/x/.local/bin/claude",
         "6000|ttys006 7000 -zsh", "7000|ttys004 4000 /Users/x/.local/bin/claude"],
        ["5000|claude -p hi"], "/dev/ttys006"
      ),
    ]
    for c in cases {
      let sent = try run(table: c.table, args: c.args)
      XCTAssertNotNil(sent, "\(c.table) \(c.args)")
      let h = headerValues(sent ?? [])
      if let tty = c.tty {
        XCTAssertTrue(h.contains("X-Claude-TTY: \(tty)"), "\(c.table): \(h)")
      } else {
        XCTAssertFalse(h.contains { $0.hasPrefix("X-Claude-TTY") }, "\(c.table): \(h)")
      }
    }
  }

  // MARK: - Helpers

  /// Runs the bridge with this process as the hook's parent; returns the curl header values.
  private func headers(table: [String], env extra: [String: String] = [:]) throws -> [String] {
    let sent = try run(table: table, env: extra)
    XCTAssertNotNil(sent, "the bridge sent nothing for \(table)")
    return headerValues(sent ?? [])
  }

  /// Each header follows a "-H".
  private func headerValues(_ args: [String]) -> [String] {
    zip(args, args.dropFirst()).filter { $0.0 == "-H" }.map(\.1)
  }

  /// Runs the bridge in `mode` with this process as the hook's parent, `table` as the process
  /// table and `args` ("pid|command line") for `ps -o args=`. Returns curl's arguments, or nil
  /// when the bridge never called curl (sent nothing). It must print nothing either way here:
  /// nothing answers, so a permission or question gets no decision from the notch.
  private func run(
    table: [String], args: [String] = [], env extra: [String: String] = [:],
    mode: String = "event"
  ) throws -> [String]? {
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let psTable = dir.appendingPathComponent("ps.txt")
    let psArgs = dir.appendingPathComponent("ps-args.txt")
    let log = dir.appendingPathComponent("curl.txt")
    try? FileManager.default.removeItem(at: log)
    try (table.joined(separator: "\n") + "\n").write(to: psTable, atomically: true, encoding: .utf8)
    try (args.joined(separator: "\n") + "\n").write(to: psArgs, atomically: true, encoding: .utf8)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/bash")
    p.arguments = [root.appendingPathComponent("hooks/claude-notch-hook.sh").path, mode]
    p.environment = [
      "PATH": dir.appendingPathComponent("bin").path + ":/usr/bin:/bin",
      "HOME": dir.path,
      "CLAUDE_NOTCH_SOCK": dir.appendingPathComponent("s.sock").path,
      "FAKE_PS": psTable.path,
      "FAKE_PS_ARGS": psArgs.path,
      "CURL_LOG": log.path,
    ].merging(extra) { _, new in new }
    let input = Pipe()
    let output = Pipe()
    p.standardInput = input
    p.standardOutput = output
    p.standardError = FileHandle.nullDevice
    try p.run()
    // permission: a Bash call, which takes the held /permission route; question: the
    // PreToolUse hook on AskUserQuestion (/question).
    let payload: String
    switch mode {
    case "permission":
      payload = #"{"hook_event_name":"PermissionRequest","session_id":"s","tool_name":"Bash","tool_input":{"command":"ls"}}"#
    case "question":
      payload = #"{"hook_event_name":"PreToolUse","session_id":"s","tool_name":"AskUserQuestion","tool_input":{}}"#
    default:
      payload = #"{"hook_event_name":"Stop","session_id":"s"}"#
    }
    input.fileHandleForWriting.write(Data(payload.utf8))
    try input.fileHandleForWriting.close()
    let printed = output.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    XCTAssertEqual(p.terminationStatus, 0)
    XCTAssertTrue(printed.isEmpty, String(decoding: printed, as: UTF8.self))
    guard FileManager.default.fileExists(atPath: log.path) else { return nil }
    return try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
  }

  private func write(_ text: String, to url: URL) throws {
    try text.write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
  }

  private func bindSocket(at path: String) throws -> Int32 {
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw XCTSkip("no socket") }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    let capacity = MemoryLayout.size(ofValue: addr.sun_path)
    XCTAssertLessThan(bytes.count, capacity, "socket path too long")
    withUnsafeMutableBytes(of: &addr.sun_path) { buf in
      for (i, b) in bytes.prefix(capacity - 1).enumerated() { buf[i] = b }
    }
    let ok = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    XCTAssertEqual(ok, 0, "bind failed")
    return fd
  }
}
