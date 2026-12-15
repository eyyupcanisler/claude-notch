# ClaudeNotch: every feature in detail

The [README](../README.md) has the short version and the install command. This page is the
long one: what each part does, the settings behind it, and how it works inside.

## What it does

- **Live status under the notch.** One thin segment per Claude Code session. With the default
  **Classic** colors: color means "needs you" and nothing else. Solid grey with a moving shine
  while it works, amber with a slow fade when it needs you, blue when it finished and you
  have not looked yet (it flashes once on arrival), red on an error, faint white when idle.
  Settings → *Genel → Görünüm → Durum renkleri* → **Renk körlüğüne uygun** (General →
  Appearance → Status colors → Colorblind-friendly) switches at once to colors that stay apart for red-green color blindness, plus shape signs:
  grey `#8E8E8E` with a moving shine = working, yellow `#F0E442` with a slow fade = needs you,
  blue `#388BFD` = done (look at it), a broken pink-red `#FB7185` bar (three short dashes) = error,
  faint white = idle; in both palettes color means something for you (needs you, error, a finished chat to look at), and the shapes
  tell the states apart even in grayscale. With Reduce Motion on, the shine and
  the fade stop, so working, needs you and done are told apart by color and brightness only.
- **"Done" means done.** When the chat's turn ends while a workflow or background agent it
  started still runs (Claude Code lists it in the `Stop` hook), the session stays "working",
  shown as "In the background: …", with no done wing or chime, no "quiet for 10 min" note
  and no "waiting for your input". The done comes when that work is back and the turn really
  ends. A background shell or monitor (a dev server, a log watch) does not hold it.
- **Nothing drops down.** Permission requests, questions, plan approvals, finished runs, errors
  and module notes never expand below the menu-bar band, so what is under it (browser tabs)
  stays clickable. The notch grows sideways instead, at the same height ("wings"): for 4 s the
  left wing says who and what, with the project and the terminal tab's title ("claude-notch ·
  Fix tests wants to run"), and the right wing the detail (the command, the question's first
  words); that chat's segment of the status line lights up (a little taller and brighter)
  while its wing shows. Then both shrink to a small colored mark (a dot and a
  shield, ?, ! or check; a count when several are waiting). Only what blocks Claude keeps its
  mark: a permission request, question, plan approval or wait for input stays until handled;
  done, errors and module notes leave none (the status line keeps them). In Quiet (which Do
  Not Disturb gives by default) only those blocking ones show, and only as the mark; in
  Meeting nothing shows beside the notch (see below). Settings →
  *Bildirimler → Çentiğin yanında yalnızca küçük bir işaret göster* (Notifications → Show only a
  small mark beside the notch; also under General → Appearance; default off) skips the 4 s of
  text. Clicking the wings opens the panel (a terminal-only question jumps to its terminal);
  hovering the notch opens the panel as before (Settings > General > Appearance > **Open the
  panel on hover**; off: the notch only swells under the pointer, and a click opens it).
- **Permission requests in the notch.** The wings show the command; allow or deny
  with **⌃⌥Y / ⌃⌥N** from any app, or click the wings to open the panel. Risky commands (`rm -rf`, `sudo`, `curl … | sh`,
  `git push --force`, `git reset --hard`, uploads of local files…) need a short hold. Nothing is ever allowed by default.
  Optional: Settings → *Bildirimler → Terminali öndeyken kanatları gizle* (Notifications → Hide
  wings while their terminal is in front; default off): while the session's terminal app is
  the front app, whichever of its tabs you are in, its permission requests, plan approvals and
  "waiting for input" notices show no wing: answer them in the terminal. A wing already showing
  goes away when you switch to that terminal. Requests still wait in the panel; one you leave
  unanswered comes back as a small mark once that terminal is no longer in front (never as the
  4 s text).
- **Answer Claude's questions.** `AskUserQuestion` options show up as buttons; pick with a click
  or **⌃⌥1…4**, send with **⌃⌥Y**. Free text and plan approval stay in the terminal.
  Prefer the terminal? Turn off Settings → *Bildirimler → Claude’un sorularını çentikte
  yanıtla* (Notifications → Answer Claude's questions in the notch): the terminal then asks at
  once, and the notch only tells you. The session's segment fades slowly in the "needs you"
  color, the wings say "<project> asks:" with the question's first words, and a click on them
  jumps to that session's terminal tab. If that terminal app (Ghostty, Terminal, iTerm2…; not an
  editor such as VS Code) is the front app when the question arrives, no wing shows: you are
  looking at the question, and **⌃⌥J** still jumps to the tab. A wing already showing goes away
  when you switch to that terminal; leave it unanswered and its small mark comes back.
- **Jump to what needs you.** **⌃⌥J** brings forward the terminal tab of the session that needs
  you most: a permission request first, then a question, plan approval or input wait, then an
  unseen error, then an unseen finished run.
- **Seen when you look (Ghostty; Accessibility optional).** A finished or waiting chat's
  segment clears when you switch to its Ghostty tab or split. By default, while Ghostty is in
  front and any Ghostty chat exists, the notch asks Ghostty for its focused terminal every 0.5 s
  and after each click. Settings → *Bildirimler → Anında güncelleme (Erişilebilirlik)*
  (Notifications → Instant updates (Accessibility)) → **Allow Accessibility…** lets the app
  watch Ghostty's focus, window and title changes instead: the segment clears the moment you
  switch, and the 0.5 s check and the click monitor stop. The permission is used for nothing
  else; the app never asks for it on its own, and without it everything works as before.
- **You are here (Ghostty).** The segment of the chat whose Ghostty tab or split you are in
  grows 1.5 pt downward, and that bottom strip is white, joined to the bar as one piece, so you
  can tell which segment is the chat in front of you. The bar keeps its own color, so the sign
  is the same whether that chat is working, idle, waiting for you or failed; no state uses solid
  white, so it never reads as a status. It moves at once when you switch tabs and goes away
  when another app comes to the front. It uses the same
  focused-terminal check as "Seen when you look" (Automation for Ghostty; Accessibility makes it
  instant), which therefore runs whenever a Ghostty chat exists, not only while one is unseen or
  waiting. Terminal and iTerm2 tabs get no mark.
- **One segment per tab.** A Claude process that is stopped (Ctrl-Z, or the old process
  `/restart` leaves behind) or a spare that Claude Code's background daemon starts ahead of
  time is not a chat. A chat that daemon runs (after `/restart` in Claude Code 2.1.328) has its
  process on a hidden terminal; the notch links it to its Ghostty tab through the tab id the
  process inherits (`GHOSTTY_SURFACE_ID`), so its colors, mark, click and "seen" stay on its tab.
  With more than 10 chats, the line keeps the chat you are in, then the most urgent ones.
- **Terminal bell (optional).** Settings → *Bildirimler → Claude Code bildirim gönderince
  terminal zilini çal* (Notifications → Ring the terminal bell when Claude Code notifies;
  default off) rings that session's terminal bell on every Claude Code notification
  (permission, question, waiting for input): Ghostty puts 🔔 on the tab until you look at it,
  Terminal and iTerm2 mark the tab (and beep, unless their bell is set to visual). In Quiet
  and Meeting only what needs an answer rings. Nothing rings while the app is not running. If Claude
  Code itself is set to ring the bell (`preferredNotifChannel`: `terminal_bell`), each
  notification rings twice.
- **The panel.** Hover the notch: every session with its status, the turn's elapsed time in
  dot-matrix digits, a rhythm strip of its tool calls, subagents, and context left. Each row
  leads with the chat's title (its terminal tab's title, known for Ghostty) and shows the
  project after it in grey; a chat without a title yet shows the project first. Click
  anywhere on a row to jump to its Ghostty / Terminal / iTerm2 tab, and the panel closes so
  the tab is in sight (a pinned panel stays open; a permission card, or a question you answer
  in the notch, keeps its clicks for its own buttons). If the tab cannot
  be reached (it was closed, or the terminal did not answer), the panel says so with the
  chat's title instead of only bringing the terminal app forward. The panel comes to the
  front each time it opens, so another app's window at the same level cannot cover it.
- **Quit in plain sight.** The panel's top bar has a power button beside Settings: a first
  click turns it into a red **Quit** pill for 3 s and a second click quits (one stray click,
  or a double-click, on a panel that opens under the pointer never ends the app). Settings →
  General → Startup has a **Quit ClaudeNotch** button, and ⌘Q works while Settings is in
  front. The right-click menu on the notch keeps its Quit item.
- **Pin and order the chats.** Hover a row and click the pin: the chat moves to the top of
  the panel and a small pin shows beside its title (click again to unpin). Press a row and
  drag it to put it anywhere among the others (pinned rows move among the pinned ones): the
  rows it passes make room, and it stays where you drop it. Without pins or drags the panel
  follows the terminal tabs as before; the status line under the notch always does, since
  its segments stand for the tabs. Pins and places survive `/clear`, `/resume` and a restart
  of the app; a chat is forgotten a day after it ended. A row with a permission card or a
  question answered in the notch is not dragged (its buttons keep their presses).
- **Every terminal.** The notch learns which app a chat runs in from the chat itself:
  TERM_PROGRAM, else the app's bundle id that macOS passes to everything started inside it
  (so iTerm2 behind tmux, Cursor, Alacritty, kitty and Claude's desktop app are known too),
  else the app found above the claude process. A click on a row selects the exact tab in
  Ghostty, iTerm2 and Terminal; any other app comes to the front, as does the terminal of a
  chat inside tmux (the pane is not selected). The first click into a terminal waits for
  macOS's "may ClaudeNotch control …?" answer before it selects the tab.
- **Plan usage for everyone.** Claude Code reports the 5-hour and weekly limits only to its
  status line, so *Connect* (Settings → General, or the installer) makes the notch's small
  bridge the status line command: it hands the numbers to the notch and then runs the
  status line you had, unchanged (none: it prints nothing). Remove puts your old one back.
  Every chat reports the numbers of its own last reply, so an idle one can send an old, lower
  figure: until a window resets, the notch keeps the highest it has read (a limit lowered
  mid-window shows after the reset or a restart of the app).
  In the open panel Claude's ring sits right beside the notch, with agy's (labelled `agy`)
  after it. When that side runs out of room, the *N working* chip and agy's ring give way,
  so nothing slides under the camera. An agy reading older than 15 minutes is greyed and
  shows its age, or is left out when the age does not fit.
- **Hide a chat.** Hover a row and click the crossed-out eye: the chat leaves the panel and the
  status line, and its terminal and process stay as they are. It comes back by itself when it
  does something new: you type in it, a turn ends or fails, or it needs you (a permission
  request, a question, a plan approval). Claude Code's "waiting for your input" notice a minute
  after a turn does not bring it back. A chat with a permission request, a question, a plan approval or an unread error cannot be hidden; one only waiting for its next prompt can. Under the rows,
  **Hidden** lists the hidden chats by title: click one to show it again, or **Show all**.
- **Small tools, all optional:** Pomodoro / focus timer (while it runs, a small ear on the
  right of the notch shows the time, inside the menu bar, so nothing covers the browser tabs
  under it; during a Pomodoro a matching ear on the left shows the round, like *2/4*, when the
  menus of the app in front leave room for it (it never covers a menu: see
  [ADR 0001](adr/0001-never-cover-what-the-user-clicks.md)). The ears grow out of the notch
  when the timer starts and dip when you pause or resume it. When a phase ends (a focus
  block, a break or a plain timer) they turn **violet**, a colour nothing else in the notch
  uses, with a soft glow breathing around them, until you see it: open the notch, click the
  timer or start the next phase (also in Quiet or Meeting, when no note shows).
  When the chime is muted (Quiet, Meeting or quiet hours), the trackpad answers a finger
  resting on it (no click) with a few pulses for 10 minutes, also with the screen off: touch
  it to check whether your timer ended. (The trackpad cannot pulse on its own, without a
  finger; noticing a resting finger uses Apple's private MultitouchSupport framework, and
  without it the alarm is only visual.) Between Pomodoro
  phases they stay out with a ▶ and the next block's length until you start it; Settings → *Modules → Timer and Pomodoro → Where the timer shows → Under the notch*
  makes the notch grow down with the time instead). **⌃⌥P with no timer going opens a
  small chooser under the notch:** press 1 (Classic 25 / 5), 2 (Deep 50 / 10) or 3 (Ultradian
  90 / 20), or ⏎ for the layout set in Settings (the white row; a custom one gets its own row);
  esc, a click elsewhere or ⌃⌥P again closes it without starting anything. A number is for
  that cycle only: Settings keeps your layout. The ⏲ menu in the panel lists the same layouts.
  Calendar reminders with a **Join** button (macOS Calendar or Google Calendar directly),
  Spotify cover and controls, a clipboard shelf with pinning (one folded line in the panel:
  click it to see the copied items), weather, plan usage, battery,
  quiet hours and three modes: Normal, Quiet and Meeting (see below).
- **Settings without leaving the notch.** ⚙ in the panel's top bar turns the panel into
  **Quick settings**: rows, status colors, open on hover, small mark only, the timer (on/off,
  where it shows, the default Pomodoro), the seven modules, Claude's sounds (one switch for all
  four, and a tick for each of permission, question, done and error; ticking one plays it),
  the mode (Normal, Quiet, Meeting) with a grey line saying why it is what it is, quiet hours,
  and an **Automatic** card (*Do Not Disturb means* Quiet or Meeting; *Detect calls*), all
  live. A line appears under a switch only when something needs you (calendar access, Spotify
  permission, no weather city, plan usage not connected). **All settings…** opens the Settings
  window for setup (Claude Code connection, calendar source and Google sign-in, weather city,
  shortcuts, permissions, language, startup). In the window each setting is one short line; its
  longer explanation is behind the ⓘ beside it. While Quick settings are open nothing behind
  them can be allowed or answered: ⌃⌥Y / ⌃⌥N bring the list back first, and a new request does
  too.
- **Light on the machine.** Event-driven: no polling loops while idle, ~40 MB with the panel
  closed. Works on external displays too (a pill stands in for the notch).

## How it works

```
Claude Code ── hook ──▶ hooks/claude-notch-hook.sh ── curl ──▶ Unix socket ──▶ ClaudeNotch.app
                                              ~/Library/Application Support/ClaudeNotch/notch.sock
```

- The socket lives in a `0700` folder, the socket itself is `0600`; there is no TCP port.
- `PermissionRequest` waits for your answer (up to ~10 min) side by side with the terminal
  prompt; answering in either place wins. If the app is not running the hook exits silently and
  Claude Code asks in the terminal as usual.
- A `PreToolUse` hook on `AskUserQuestion` holds the question until you answer it in the notch;
  switching to that session's terminal tab hands it back to the terminal. With *Claude’un
  sorularını çentikte yanıtla* (Answer Claude's questions in the notch) off, the app answers that hook empty at once, so Claude Code asks in
  the terminal as usual and the fire-and-forget `PreToolUse` / `PermissionRequest` events only
  tell the notch that Claude is asking.
- A headless run started from inside a chat (`claude -p` from its Bash tool, a script it runs,
  a fan-out of `claude -p` workers) is part of that chat's work, so the hook sends nothing
  for it: no row, no "done" chime or wing for each run, no card. The hook knows such a run
  by three things together: print mode (`-p` / `--print`), no terminal, and a Claude Code
  chat with a terminal above it whose shell (its Bash tool, a hook, a script) started it. Any
  other claude reports as before, including a `claude -p` you start in a terminal yourself,
  a chat that another claude starts directly (no shell in between), and the chats of editors
  and Claude's desktop app.

## Shortcuts

| Keys | Action |
| --- | --- |
| ⌃⌥Space | Open the panel with the keyboard |
| ⌃⌥Y / ⌃⌥N | Allow / deny the request on screen (questions: send / answer in terminal) |
| ⌃⌥1 … ⌃⌥4 | Pick an option of the question on screen (only while one is shown) |
| ⌃⌥J | Jump to the terminal tab of the session that needs you |
| ⌃⌥P | No timer going: the Pomodoro chooser. Running / paused: pause / resume. Between phases: the next one |
| ⌃⌥V | Copy the newest shelf item back to the clipboard |

All of them except ⌃⌥1 … ⌃⌥4 can be changed in Settings → *Kısayollar* (Shortcuts); the option
keys stay ⌃⌥1 … ⌃⌥4 with every preset. **Caps Lock kullan (Hyper tuşu)** (Use Caps Lock (Hyper
key)) there switches every shortcut to ⌃⌥⇧⌘ + the same key (Caps Lock + Y allows, Caps Lock + J
jumps...), and **Varsayılana dön** (Reset to defaults) goes back to ⌃⌥. Nothing changes until
you press one of them. The Hyper preset needs a tool that turns Caps Lock
into ⌃⌥⇧⌘: Raycast (Settings → Advanced → Hyper Key), Hyperkey or Karabiner-Elements.

## Normal, Quiet, Meeting: Do Not Disturb and calls

How much ClaudeNotch may interrupt is one of three modes, picked in Quick settings (*Sound →
Mode*), in the 🔔 menu of the panel's top bar, or in Settings → Notifications:

- **Normal:** everything (permission requests, questions, plan approvals, waits for input,
  finished runs, errors, module notes) shows its text for 4 s, or its mark at once with *Show
  only a small mark*, and plays your ticked sounds; afterwards only what blocks Claude
  (permission, question, plan, waiting) keeps a mark, until you handle it.
- **Quiet:** only what blocks Claude shows (in either question mode), and only as the small
  mark, never the 4 s text; it stays until you handle it. **Nothing makes a sound**: not
  Claude's sounds, not the timer or calendar chimes. Finished runs, errors and module notes
  show nothing beside the notch; the status line and the panel still show them.
- **Meeting:** nothing shows beside the notch and nothing makes a sound; everything waits in
  the panel. Marks are hidden, not dropped: what still waits for you shows again when the
  meeting ends.

In every mode a finished timer still turns violet (the trackpad pulses answer a touch when the
chime is muted), the panel shows everything when you open it, and the terminal bell rings in
Quiet and Meeting only for a notification that needs an answer.

**Automatic.** The mode follows two things by itself, and the strongest one wins (Meeting over
Quiet over Normal):

- **A Focus**, Do Not Disturb or any other: ClaudeNotch reads
  `~/Library/DoNotDisturb/DB/Assertions.json` (every Focus that is on, by hand or by a
  schedule, is a record there) and watches it for changes. *Do Not Disturb means* picks what a
  Focus gives: Quiet (the default) or Meeting.
- **Calls** (*Detect calls*, on by default): a microphone in use by any app gives Quiet, a
  camera in use gives Meeting, the same thing the orange and green dots in the menu bar show.
  ClaudeNotch only asks macOS whether they are in use (CoreAudio and CoreMediaIO): it opens no
  device, records nothing and needs no permission. Dictation is not a call: Superwhisper,
  Claude Code's and agy's voice input (and a few well-known dictation apps) never switch the
  mode. Your own choice comes back 30 s after both are off, so a short gap in a call does not
  flip the mode; meanwhile the line says so ("The camera is off now: Meeting ends within
  30 s.").

While something automatic is on, the weaker choices are greyed (in the Settings window they
are left out of the list) and the line under the mode says why ("The camera is in use: Meeting until it ends."). A stronger choice of your own
still applies, and your choice is kept for when the automatic one ends. To override a wrong
detection, turn *Detect calls* off.

Settings → *Bildirimler → Odağı açık say* (Notifications → Treat Focus as on; default off) is a
backup: Focus counts as on when macOS or this switch says so. If the app cannot read that file
(missing, or blocked by privacy settings; the Notifications tab then says *macOS Odak durumu
okunamıyor* (Can't read the macOS Focus state)), two Shortcuts automations can switch it for you:

1. Shortcuts → Settings → Advanced: turn on **Allow Running Scripts**.
2. Automation → New Automation → **Focus** → Do Not Disturb → **When Turning On**, Run
   Immediately. Add the action **Run Shell Script** with:
   ```sh
   /usr/bin/defaults write com.eyyupcan.claudenotch focusActive -bool true; /usr/bin/notifyutil -p com.eyyupcan.claudenotch.focus
   ```
3. A second automation for **When Turning Off**, with `-bool false` in the same command.

The app reads the new value at once. Other Focus modes work the same way. With
`CLAUDE_NOTCH_DEBUG=1`, `/debug/state` shows what the app sees under `ui.focus` (`file`: on /
off / unknown, `file_readable`, `file_error` (why it can't be read), `shortcuts`, `on`), and
the mode under `ui.mode` (`chosen`, `now`, `reason`, `floor`, `microphone`, `camera`, and what
macOS said before the 30 s hold as `raw_microphone`, `raw_camera`).

## VPN

Settings → *Modules → VPN state beside the notch* and Quick settings → *VPN* (one stored value,
`module.vpn`; on by default). It works with any VPN app, and it can be told more by a VPN
script.

**What shows.**

- **Steadily connected:** a small closed jade lock right of the notch (beside Spotify's right
  ear when that shows, inside the timer's ear), in Normal, Quiet and Meeting alike. A VPN that
  is already up when the app starts just shows; no animation. Like the timer's ear on the same
  side, the lock's ear (22 pt) never tucks: a thinner ear would cut the lock in half under the
  camera housing.
- **Four moments**, in **Normal only** (the rule module notes follow; in Quiet and Meeting the
  state still changes, but nothing moves). None makes a sound.
  - *Connecting* (a script said so): an open lock that loops while the reconnect runs (it rests
    after 60 s without news; after 3 minutes without news the connect is over, and the lock
    follows the interfaces again).
  - *Connected*: the lock clicks shut, once.
  - *Dropped*: the seal breaks, the lock sags, and after 3 s it leaves.
  - *Failed* (a script said so): the lock turns red with "!" and shakes; then the wings say
    "VPN didn't connect" with the reason, or "no reason given". The red lock stays until you
    open the panel (or right away, if the panel was open) or the VPN does something new; with
    a tunnel still up, the steady lock then comes back.
- **The panel** always shows the state, in every mode: a line under it, "VPN connected · since
  09:41", "VPN connecting… · 0:12", "VPN didn't connect · <reason> · 09:41" or "VPN dropped at
  09:41" (for 10 minutes). The label is just "VPN": click the lock hanging on the panel's
  bottom edge, or the line, to add which VPN it is and its address ("· Work VPN · 10.8.0.6");
  it hides again when the panel closes. Clicks only show information: the app never runs a
  command.

The name is the one a script sent, else the name of the macOS network service on that
interface (VPN apps that register one, such as Tailscale, WireGuard or Cisco, appear with their
own name), else the interface ("utun4").

**How it knows.** The app watches SystemConfiguration's interface events
(`State:/Network/Interface/…/IPv4`, `…/IPv6`, `State:/Network/Global/IPv4`) and on each one
re-reads the interfaces with `getifaddrs`. A VPN is connected when an interface named `utun…`,
`ipsec…`, `ppp…`, `tun…` or `tap…` is up and running and has an IPv4 address or a
non-link-local IPv6 address (macOS's own `utun` interfaces carry only `fe80::` addresses and
never count). A tunnel counts after 400 ms; a drop and return within 2 s is no change, so a
short flap shows nothing. Nothing is polled and nothing is sent over the network: the only
timer is the one wake that ends such a wait.

**The sender** tells the notch what the interfaces cannot show:

```
claude-notch-vpn.sh <connecting|connected|failed|disconnected> [name] [reason]
```

It lives in `~/Library/Application Support/ClaudeNotch/` (put there when the app is installed
and at every launch, whether or not Claude Code is connected; `install.sh --uninstall` removes
it) and inside the app at `ClaudeNotch.app/Contents/Resources/`. It posts one JSON
report to the app's socket (`POST /vpn`), prints nothing and never evaluates its arguments; the
name is cut to 40 characters, the reason to 80, and control characters become spaces (the app
checks the same again, caps stacked accent marks, and refuses anything else). Exit codes: **0**
the notch took it (in Quiet and Meeting only the panel shows it); **1** it did not (the app is
not running, the VPN module is off, the report was refused); **2** bad arguments, also with
`HOME` unset. Interfaces decide up and down; a script's *connected* is trusted until the
interfaces next change, its *disconnected* for the 10 minutes the drop shows (a tunnel the
interfaces still see, such as another VPN, then brings the lock back), and its *connecting*
and *failed* add the moments. A *disconnected* during a connect that never got up just ends it,
with no "dropped". A reconnect script can fall back to its own banner when the notch did not
take the report; that fallback is the script's own business:

```sh
claude-notch-vpn.sh connecting "Work VPN"
if ! reconnect-my-vpn; then
  claude-notch-vpn.sh failed "Work VPN" "login rejected" \
    || osascript -e 'display notification "Login rejected" with title "Work VPN"'
fi
```

With `CLAUDE_NOTCH_DEBUG=1`, `/debug/state` shows the module under `ui.vpn` (`enabled`,
`phase`, `ear`, `interface`, `failed_seen`, `revealed`, `one_shot`).

## Google Calendar (optional)

ClaudeNotch can read Google Calendar directly with **your own** OAuth client (read-only):
create a Google Cloud project, enable the Calendar API, add an OAuth consent screen and a
**Desktop app** client, download its JSON and pick it in Settings → *Modüller* → *Takvim* (Modules → Calendar). The
step-by-step guide is in the [Turkish README](../README.tr.md#google-takvim-doğrudan-bağlantı).
Your client and tokens stay on your Mac in a `0600` file; nothing is sent anywhere but Google.

## Privacy

Everything runs locally. ClaudeNotch talks to Claude Code through a local socket and to the
network only for the modules you turn on (weather from Open-Meteo, Google Calendar, Spotify
artwork). The VPN module only watches the Mac's own network interfaces; it sends nothing. The clipboard shelf never keeps items marked concealed by password managers.
Unpinned shelf items live in a temporary folder and are deleted when the shelf is turned off or
the app restarts; pinned items stay on disk. Settings → *Modüller* (Modules) has two opt-in
options: *Sabitlenmemiş öğeleri sil* (Remove unpinned items after) 1, 3 or 7 days (default:
never) and *Raf kapatılınca sabitlenenleri de sil* (Delete pinned items when the shelf is turned
off; default: off).

## Development

```sh
swift build && swift test   # logic and its tests: ClaudeNotchCore; view layout: ClaudeNotchTests
scripts/demo/record.sh      # re-records docs/demo.gif with made-up sessions (needs ffmpeg)
scripts/make-release.sh 1.0.1  # builds the zip and publishes a GitHub release
```

`CLAUDE_NOTCH_DEBUG=1` enables `/debug/*` routes on the socket for UI tests; see the Turkish
README for the details.

When a click on the notch seems to do nothing, the unified log says where it stopped: whether
the press reached the panel or went to another app, and how each jump to a terminal ended
(`terminal`, `directory`, `tab_missed` with the Apple Event error, ...). It holds no chat
names or paths.

```sh
log show --last 1h --style compact --predicate 'subsystem == "com.eyyupcan.claudenotch"'
```
