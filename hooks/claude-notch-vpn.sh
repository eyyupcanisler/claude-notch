#!/bin/bash
# ClaudeNotch VPN sender: claude-notch-vpn.sh <connecting|connected|failed|disconnected> [name] [reason]
# Tells the app which state a VPN is in, so the notch can show it.
# Exit 0: the app took the report (in Quiet and Meeting only its panel shows it). 1: it did not
# (no app, the VPN module off, a refused report). 2: bad arguments. Prints nothing, even with
# HOME unset; a caller can fall back to its own banner on exit 1.
set -u

[ "$#" -ge 1 ] && [ "$#" -le 3 ] || exit 2
STATE="$1"
case "$STATE" in
  connecting | connected | failed | disconnected) ;;
  *) exit 2 ;;
esac

if [ -n "${CLAUDE_NOTCH_SOCK:-}" ]; then
  SOCK="$CLAUDE_NOTCH_SOCK"
elif [ -n "${HOME:-}" ]; then
  SOCK="$HOME/Library/Application Support/ClaudeNotch/notch.sock"
else
  exit 1
fi

# clean <value> <max>: control bytes become spaces, the value is cut to <max> characters
# (not bytes), then escaped for a JSON string. The value is only ever data, never evaluated.
clean() {
  local v="$1" max="$2"
  v="$(printf '%s' "$v" | LC_ALL=C tr '\001-\037\177' ' ')"
  local LC_ALL=en_US.UTF-8
  v="${v:0:$max}"
  v="${v//\\/\\\\}"
  v="${v//\"/\\\"}"
  printf '%s' "$v"
}

BODY="{\"state\":\"$STATE\""
if [ "$#" -ge 2 ]; then
  NAME="$(clean "$2" 40)"
  if [ -n "$NAME" ]; then BODY="$BODY,\"name\":\"$NAME\""; fi
fi
if [ "$#" -ge 3 ]; then
  REASON="$(clean "$3" 80)"
  if [ -n "$REASON" ]; then BODY="$BODY,\"reason\":\"$REASON\""; fi
fi
BODY="$BODY}"

[ -S "$SOCK" ] || exit 1

code="$(printf '%s' "$BODY" | curl -s -o /dev/null -w '%{http_code}' --unix-socket "$SOCK" \
  --connect-timeout 1 --max-time 3 -X POST -H 'Expect:' -H 'Content-Type: application/json' \
  --data-binary @- http://localhost/vpn 2>/dev/null)" || exit 1
case "$code" in
  2??) exit 0 ;;
  *) exit 1 ;;
esac
