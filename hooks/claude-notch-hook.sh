#!/bin/bash
# ClaudeNotch hook bridge.
# Usage: claude-notch-hook.sh <event|permission>
#   event      fire-and-forget: forwards the hook JSON from stdin to the app.
#   permission blocking: waits for the user's decision in the notch and prints it.
# Never prints a decision on failure/timeout; the terminal dialog stays authoritative.
set -u

MODE="${1:-event}"
SOCK="${CLAUDE_NOTCH_SOCK:-$HOME/Library/Application Support/ClaudeNotch/notch.sock}"
TERM_NAME="${TERM_PROGRAM:-}"
if [ -n "${CURSOR_TRACE_ID:-}" ]; then TERM_NAME="cursor"; fi
# The app the chat runs in, whatever its TERM_PROGRAM: macOS gives every app it launches its
# bundle id in __CFBundleIdentifier, and everything started inside inherits it (iTerm2's shells
# carry com.googlecode.iterm2 even behind tmux, which sets TERM_PROGRAM=tmux; Claude's desktop
# app and editors carry theirs). Only a bundle-id-shaped value goes out; the app checks it again.
TERM_BUNDLE="${__CFBundleIdentifier:-}"
case "$TERM_BUNDLE" in
  *[!A-Za-z0-9.-]* | "" | .* | *..*) TERM_BUNDLE="" ;;
esac
[ "${#TERM_BUNDLE}" -le 128 ] || TERM_BUNDLE=""
PERMISSION_MAX_TIME="${CLAUDE_NOTCH_PERMISSION_MAX_TIME:-590}"

if [ ! -S "$SOCK" ]; then
  exit 0
fi

INPUT="$(cat)"
if [ -z "$INPUT" ]; then
  exit 0
fi

# Session identity. Claude Code runs hooks detached (our tty is "??"); the hook's parent is the
# claude process, possibly behind `sh -c` wrappers. Walk up through shell wrappers only and take
# the tty + pid of the first non-shell ancestor if that is claude (or node, or Claude Code's
# versioned build) and has a tty. A
# claude started without a terminal (e.g. `claude -p` from another session's Bash tool) sends
# no identity: walking further would attach it to the OUTER session's tty and pid.
# The tty + pid let the app focus the exact terminal tab and notice when the session dies.
# Claude Code exports its own pid to hooks as CLAUDE_PID: the ancestor with that pid is the
# chat whatever its process is named (bun, a renamed binary). It is only trusted on the way up,
# never on its own: a value inherited from an outer session names that session, not this one.
# Every shell counts as a wrapper (hooks run through the user's shell, fish included).
OWN_PID="${CLAUDE_PID:-}"
case "$OWN_PID" in "" | *[!0-9]*) OWN_PID="" ;; esac
CLAUDE_TTY=""
CLAUDE_PID=""
# The claude found without a terminal, and its parent: checked below for a headless run inside
# a chat.
DETACHED_PID=""
DETACHED_PPID=""
p="$PPID"
for _ in 1 2 3 4 5 6 7 8; do
  case "$p" in "" | *[!0-9]*) break ;; esac
  [ "$p" -gt 1 ] || break
  line="$(ps -o tty=,ppid=,comm= -p "$p" 2>/dev/null)" || break
  read -r t pp comm <<<"$line"
  [ -n "$t" ] || break
  name="${comm##*/}"
  name="${name#-}"
  # Claude Code also runs as its versioned build, named only by its version
  # (~/.local/share/claude/versions/2.1.328): a chat /restart brings back runs that way.
  case "$comm" in */claude/versions/*) name="claude" ;; esac
  if [ -n "$OWN_PID" ] && [ "$p" = "$OWN_PID" ]; then name="claude"; fi
  case "$name" in
    sh | bash | zsh | dash | fish | ksh | mksh | tcsh | csh)
      p="$pp"
      ;;
    claude | node)
      if [ "$t" != "??" ]; then
        CLAUDE_TTY="/dev/$t"
        CLAUDE_PID="$p"
      else
        DETACHED_PID="$p"
        DETACHED_PPID="$pp"
      fi
      break
      ;;
    *)
      break
      ;;
  esac
done
case "$CLAUDE_TTY" in
  /dev/ttys[0-9]*) ;;
  *) CLAUDE_TTY="" CLAUDE_PID="" ;;
esac

# Whether pid $1 runs in print mode (`claude -p` / `--print`): a word of its command line.
is_print_run() {
  local args
  args="$(ps -ww -o args= -p "$1" 2>/dev/null)" || return 1
  case " $args " in
    *" -p "* | *" --print "*) return 0 ;;
  esac
  return 1
}

is_shell() {
  case "$1" in
    sh | bash | zsh | dash | fish | ksh | mksh | tcsh | csh) return 0 ;;
  esac
  return 1
}

# Whether the run whose parent is pid $1 was started by a command of a Claude Code chat with a
# terminal: walking up, the first such chat has a shell right below it on the way (its Bash
# tool, a hook or a script runs through one). Anything may sit between that shell and the run
# (`time`, a Python or shell script that starts the runs, another headless run). A claude that
# a chat starts directly, with no shell (a worker it supervises), does not count. An npm
# install runs as `node`: that counts when its command line names claude.
under_a_chat() {
  local q="$1" below="claude" line t pp comm name i
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16; do
    case "$q" in "" | *[!0-9]*) return 1 ;; esac
    [ "$q" -gt 1 ] || return 1
    line="$(ps -o tty=,ppid=,comm= -p "$q" 2>/dev/null)" || return 1
    read -r t pp comm <<<"$line"
    name="${comm##*/}"
    name="${name#-}"
    case "$comm" in */claude/versions/*) name="claude" ;; esac
    if [ "$name" = "node" ]; then
      case "$(ps -ww -o args= -p "$q" 2>/dev/null)" in *claude*) name="claude" ;; esac
    fi
    if [ "$name" = "claude" ] && [ -n "$t" ] && [ "$t" != "??" ]; then
      is_shell "$below"
      return
    fi
    below="$name"
    q="$pp"
  done
  return 1
}

# A headless run started from inside a chat (`claude -p` from its Bash tool, a script it runs,
# a fan-out of `claude -p` workers) is part of that chat's turn, not a chat of its own, so it
# sends nothing: no row in the notch, no "done" chime and wing for each run, no card. On
# 14 Dec 2026 a chat that measured six folders with `claude -p "Reply with just: ok"` made
# the notch chime "done" six times. Only a run in print mode, without a terminal, started by
# a command of a chat that has one is left out; any other claude reports as before (an
# editor's or the desktop app's chat has no terminal either, but no chat above it). The run
# then behaves as it would without the notch: a permission or question stays with the run.
if [ -n "$DETACHED_PID" ] && is_print_run "$DETACHED_PID" && under_a_chat "$DETACHED_PPID"; then
  exit 0
fi

# Git branch of the session's cwd, only on SessionStart / UserPromptSubmit, capped at 300 ms.
git_branch() {
  local dir="$1" tmp gp i b
  [ -n "$dir" ] && [ -d "$dir" ] || return 0
  command -v git >/dev/null 2>&1 || return 0
  tmp="$(mktemp "${TMPDIR:-/tmp}/claude-notch-git.XXXXXX" 2>/dev/null)" || return 0
  GIT_OPTIONAL_LOCKS=0 git -C "$dir" branch --show-current >"$tmp" 2>/dev/null &
  gp=$!
  for i in 1 2 3 4 5 6; do
    kill -0 "$gp" 2>/dev/null || break
    sleep 0.05
  done
  if kill -0 "$gp" 2>/dev/null; then
    kill "$gp" 2>/dev/null
    wait "$gp" 2>/dev/null
    rm -f "$tmp"
    return 0
  fi
  wait "$gp" 2>/dev/null
  b="$(head -n 1 "$tmp" | LC_ALL=C tr -d '\000-\037\177')"
  rm -f "$tmp"
  printf '%s' "${b:0:200}"
}

BRANCH=""
if [ "$MODE" != "permission" ] && command -v jq >/dev/null 2>&1; then
  case "$INPUT" in
    *SessionStart* | *UserPromptSubmit*)
      EV_NAME="$(printf '%s' "$INPUT" | jq -r '.hook_event_name // empty' 2>/dev/null)"
      case "$EV_NAME" in
        SessionStart | UserPromptSubmit)
          EV_CWD="$(printf '%s' "$INPUT" | jq -r '.cwd // empty' 2>/dev/null)"
          BRANCH="$(git_branch "$EV_CWD")"
          ;;
      esac
      ;;
  esac
fi

HEADERS=(-H 'Expect:' -H 'Content-Type: application/json' -H "X-Term-Program: $TERM_NAME")
if [ -n "$TERM_BUNDLE" ]; then
  HEADERS+=(-H "X-Term-Bundle: $TERM_BUNDLE")
fi
if [ -n "$CLAUDE_TTY" ]; then
  HEADERS+=(-H "X-Claude-TTY: $CLAUDE_TTY" -H "X-Claude-PID: $CLAUDE_PID")
fi
if [ -n "$BRANCH" ]; then
  HEADERS+=(-H "X-Git-Branch: $BRANCH")
fi

send_event() {
  printf '%s' "$INPUT" | curl -s --unix-socket "$SOCK" --connect-timeout 1 --max-time 3 \
    "${HEADERS[@]}" --data-binary @- http://localhost/event >/dev/null 2>&1
}

if [ "$MODE" != "permission" ] && [ "$MODE" != "question" ]; then
  send_event
  exit 0
fi

if ! command -v jq >/dev/null 2>&1; then
  exit 0
fi

TOOL="$(printf '%s' "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null)"
ROUTE=permission
if [ "$MODE" = "question" ]; then
  # PreToolUse(AskUserQuestion): held until answered in the notch; an empty reply lets the
  # terminal ask as usual.
  [ "$TOOL" = "AskUserQuestion" ] || exit 0
  ROUTE=question
  TOOL=""
fi
case "$TOOL" in
  AskUserQuestion | ExitPlanMode)
    # Needs terminal interaction: only tell the notch, never decide.
    send_event
    exit 0
    ;;
  "")
    [ "$ROUTE" = "question" ] || exit 0
    ;;
esac

OUT="$(mktemp "${TMPDIR:-/tmp}/claude-notch.XXXXXX" 2>/dev/null)" || exit 0
PID=""
cleanup() {
  if [ -n "$PID" ]; then kill "$PID" 2>/dev/null; fi
  rm -f "$OUT"
}
trap cleanup EXIT
trap 'exit 0' HUP INT TERM

curl -s -f --unix-socket "$SOCK" --connect-timeout 1 --max-time "$PERMISSION_MAX_TIME" \
  "${HEADERS[@]}" --data-binary @- -o "$OUT" "http://localhost/$ROUTE" <<<"$INPUT" \
  >/dev/null 2>&1 &
PID=$!
wait "$PID"
RC=$?
PID=""
if [ "$RC" -ne 0 ] || [ ! -s "$OUT" ]; then
  exit 0
fi

if jq -e 'type == "object" and has("hookSpecificOutput")' "$OUT" >/dev/null 2>&1; then
  jq -c . "$OUT"
fi
exit 0
