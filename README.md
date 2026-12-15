<div align="center">

<img src="docs/icon.png" width="128" alt="ClaudeNotch icon">

# ClaudeNotch

**Your MacBook notch, watching your Claude Code sessions.**
See when a chat finishes or needs you, answer permission prompts without going back to the
terminal, and jump to the right tab with one click.

**English** · [Türkçe](README.tr.md)

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-111?logo=apple)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
![License: MIT](https://img.shields.io/badge/license-MIT-2ea44f)

<img src="docs/demo.gif" width="680" alt="ClaudeNotch: a permission request, a question and a finished run in the notch">

</div>

## Install

Paste this into Terminal (any terminal):

```sh
curl -fsSL https://raw.githubusercontent.com/eyyupcanisler/claude-notch/main/install.sh | bash
```

That one command:

1. gets the app (it builds it on your Mac, 1-3 minutes) and puts it in `~/Applications`;
2. connects Claude Code: hooks for status and permission requests, and the status line for
   your plan usage (it backs up `~/.claude/settings.json` first; your other settings, and
   any status line you already have, keep working as they are);
3. turns on *Open at login* and starts the app.

Your next Claude Code message shows up in the notch. Run the same command again to update.

**You need:** macOS 14 or later and [Claude Code](https://claude.com/claude-code). The build
needs Apple's Command Line Tools; if they are missing, the installer opens their install
window, and you run the command again afterwards. On macOS 14 it also needs `jq` (it installs
it with Homebrew when Homebrew is there; macOS 15 and later have it).

**First click on a chat:** macOS asks once whether ClaudeNotch may control your terminal
(*Automation*). Click **Allow**, or the click cannot select the chat's tab.

**Settings:** ClaudeNotch has no Dock icon. Open it again from Spotlight to see its Settings.

**Quit:** the power button in the panel's top bar (click it, then click the red **Quit**), or
Settings → General → **Quit ClaudeNotch** (⌘Q works there too). Open it from Spotlight to
start it again.

**Uninstall:**

```sh
curl -fsSL https://raw.githubusercontent.com/eyyupcanisler/claude-notch/main/install.sh | bash -s -- --uninstall
```

This removes the app, the hooks and the status line bridge, and puts your old status line back.

## What you get

- **A status line under the notch:** one segment per chat. Grey = working, amber = needs you,
  blue = finished and not looked at yet, red = error.
- **Wings beside the notch** say which chat wants what (a permission, a question, a finished
  run) for 4 seconds, then shrink to a small mark. Nothing ever drops down over your tabs.
- **Permission requests in the notch:** allow or deny with **⌃⌥Y / ⌃⌥N** from any app. Risky
  commands need a short hold.
- **Answer Claude's questions** with a click or **⌃⌥1…4**.
- **The panel** (hover the notch): every chat with its status and time. Click a row to jump to
  its terminal tab. **Pin** a chat to keep it on top, **drag** rows into your own order, or
  **hide** one until it does something new.
- **Plan usage:** your 5-hour and weekly limits in the panel, with a warning at 80% and 95%
  of the 5-hour limit (and of the weekly one, if you turn that on).
- **Small extras, all optional:** focus timer (a small ear beside the notch while it runs, so
  your browser tabs stay free), calendar reminders with a Join button, Spotify,
  clipboard shelf, weather, quiet hours, and Normal / Quiet / Meeting modes that follow Do Not
  Disturb and your calls (microphone or camera in use) by themselves.
- **VPN state:** a small lock beside the notch while any VPN is connected, and a short look
  when it connects, drops or fails (see [VPN](#vpn) below).

The app speaks English and Turkish: it follows your Mac's language (Settings → General →
Language changes it). Every feature in detail, with its settings:
[docs/FEATURES.md](docs/FEATURES.md).

## VPN

On by default (Settings → Modules → *VPN state beside the notch*, or Quick settings → *VPN*).
While a VPN is connected, a small lock sits right of the notch, in every mode. When the VPN
connects, drops or fails, the lock plays a short animation, and a failed connect says "VPN
didn't connect" with its reason beside the notch; these moments show in Normal only (Quiet and
Meeting stay still, and nothing ever makes a sound). Open the panel and click the lock or the
line under the panel to see which VPN it is and its address.

It works with any VPN app: ClaudeNotch watches macOS's own network-interface events and sends
nothing over the network. A VPN script can also report what the interfaces cannot show
(connecting, a failure and its reason, the VPN's name) with one line, and fall back to its own
banner when the notch did not take it (the app is not running, or the VPN module is off):

```sh
~/Library/Application\ Support/ClaudeNotch/claude-notch-vpn.sh connected "Work VPN" \
  || osascript -e 'display notification "Connected" with title "Work VPN"'
```

The states are `connecting`, `connected`, `failed` (with an optional reason as the third
argument) and `disconnected`. The script exits 0 only when the notch took the report (1: the
app is not running or the VPN module is off; 2: bad arguments) and prints nothing. In Quiet and
Meeting the notch takes the report but only its panel shows it, so a script that needs a
visible alert there shows its own. The app puts the script in Application Support (the path
above) when it is installed and at every launch, whether or not Claude Code is connected, and
`install.sh --uninstall` removes it; a copy also travels inside the app
(`ClaudeNotch.app/Contents/Resources/`). Details: [docs/FEATURES.md](docs/FEATURES.md#vpn).

## Terminals

| Terminal | Click a chat | Tab titles, "seen when you look", "you are here", tab order |
| --- | --- | --- |
| Ghostty | selects the exact tab or split | yes |
| iTerm2 | selects the exact tab and pane | not yet |
| Terminal | selects the exact tab | not yet |
| Anything else (Warp, WezTerm, kitty, VS Code, Cursor…) | brings the app to the front | no |

ClaudeNotch learns the terminal from each chat itself, also when the terminal sets no
`TERM_PROGRAM`. A chat inside tmux brings its terminal app to the front (the tmux pane is not
selected).

## Shortcuts

| Keys | Action |
| --- | --- |
| ⌃⌥Space | Open the panel with the keyboard |
| ⌃⌥Y / ⌃⌥N | Allow / deny the request on screen (questions: send / answer in terminal) |
| ⌃⌥1 … ⌃⌥4 | Pick an option of the question on screen |
| ⌃⌥J | Jump to the chat that needs you |
| ⌃⌥P | Choose a Pomodoro (1 Classic, 2 Deep, 3 Ultradian, ⏎ your Settings one); while one runs: pause / resume |
| ⌃⌥V | Copy the newest shelf item back |

Change them in Settings → Shortcuts (there is a Caps Lock "Hyper key" preset too).

## Something is off?

- **"Can't tell which terminal …"**: the chat started before ClaudeNotch was connected, or
  with an old hook. Run the install command again, then send one message in that chat.
- **No plan usage %**: Settings → General → *Claude Code connection* → *Status line* →
  **Connect**. The numbers appear
  after Claude Code next updates its status line (send any message).
- **A click does nothing**: System Settings → Privacy & Security → Automation → ClaudeNotch →
  turn your terminal on.
- **Do Not Disturb doesn't quiet the notch**: macOS lets ClaudeNotch read the Focus state only
  with Full Disk Access. System Settings → Privacy & Security → **Full Disk Access** → turn
  ClaudeNotch on (it is often listed already, switched off), then quit and reopen it. Settings
  → Notifications says so too, with a button to that page. Without Full Disk Access, two
  Shortcuts automations can tell the app instead:
  [the steps](docs/FEATURES.md#normal-quiet-meeting-do-not-disturb-and-calls).
- **See what happened**: `log show --last 1h --style compact --predicate 'subsystem == "com.eyyupcan.claudenotch"'`

## Build it yourself

```sh
git clone https://github.com/eyyupcanisler/claude-notch.git
cd claude-notch
./install.sh                  # builds this checkout and does everything the one-liner does
swift build && swift test     # logic and most tests: Core; view layout: ClaudeNotchTests
```

`./install.sh --help` lists its options (`--no-statusline`, `--no-login`, …).

## Privacy

Everything runs on your Mac. Claude Code talks to the app through a local socket (no network
port). The network is used only by the modules you turn on (weather, Google Calendar, Spotify
artwork). Details: [docs/FEATURES.md#privacy](docs/FEATURES.md#privacy).

## License

[MIT](LICENSE) © 2026 Eyyupcan Isler. ClaudeNotch is a personal open-source project, not an
Anthropic product.
