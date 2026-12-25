#!/bin/bash
set -euo pipefail

export PATH="$HOME/.brew/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

CONTEXT_CARDS=${CONTEXT_CARDS:-"app,media,focus,system"}

has_card() {
  echo ",${CONTEXT_CARDS}," | grep -qi ",$1,"
}

front_app() {
  osascript -e "tell application \"System Events\" to get name of first process whose frontmost is true" 2>/dev/null || true
}

front_window() {
  osascript -e "tell application \"System Events\" to tell (first process whose frontmost is true) to get name of front window" 2>/dev/null || true
}

browser_tab() {
  local app="$1"
  case "$app" in
    "Google Chrome"|"Chromium"|"Microsoft Edge")
      osascript -e "tell application \"$app\" to if it is running then return title of active tab of front window" 2>/dev/null || true
      ;;
    "Arc")
      osascript -e "tell application \"Arc\" to if it is running then return title of active tab of front window" 2>/dev/null || true
      ;;
    "Safari")
      osascript -e "tell application \"Safari\" to if it is running then return name of current tab of front window" 2>/dev/null || true
      ;;
    *)
      ;;
  esac
}

media_now_playing() {
  local s m
  s=$(osascript -e "tell application \"Spotify\" to if it is running and player state is playing then return artist of current track & \" — \" & name of current track" 2>/dev/null || true)
  if [ -n "$s" ]; then
    echo "Spotify: $s"
    return
  fi
  m=$(osascript -e "tell application \"Music\" to if it is running and player state is playing then return artist of current track & \" — \" & name of current track" 2>/dev/null || true)
  if [ -n "$m" ]; then
    echo "Music: $m"
    return
  fi
  echo "(none)"
}

focus_status() {
  # macOS 12+ keeps Focus assertions in ~/Library/DoNotDisturb/DB/Assertions.json.
  local out
  out=$(python3 - <<'PY'
import json, os
path = os.path.expanduser("~/Library/DoNotDisturb/DB/Assertions.json")
try:
    data = json.load(open(path))
except Exception:
    print("(unknown)")
    raise SystemExit(0)
records = []
try:
    records = data["data"][0].get("storeAssertionRecords") or []
except Exception:
    pass
if not records:
    print("Off")
    raise SystemExit(0)
names = {
    "com.apple.donotdisturb.mode.default": "Do Not Disturb",
    "com.apple.focus.work": "Work",
    "com.apple.focus.personal": "Personal",
    "com.apple.focus.sleep": "Sleep",
    "com.apple.focus.reduce-interruptions": "Reduce Interruptions",
}
active = []
for rec in records:
    details = rec.get("assertionDetails") or {}
    ident = details.get("assertionDetailsModeIdentifier") or details.get("assertionDetailsIdentifier") or ""
    if not ident:
        continue
    name = names.get(ident, ident.rsplit(".", 1)[-1].replace("-", " ").title())
    if name not in active:
        active.append(name)
print(", ".join(active) if active else "On")
PY
  ) || true
  echo "${out:-(unknown)}"
}

system_status() {
  local batt vol bri
  batt=$(pmset -g batt 2>/dev/null | awk -F';' 'NR==2{n=split($1,a," "); print a[n]}' | head -n1)
  vol=$(osascript -e "output volume of (get volume settings)" 2>/dev/null || echo "?")
  if command -v brightness >/dev/null 2>&1; then
    bri=$(brightness -l | awk '/brightness/ {print $4}' | head -n1)
    bri=${bri:-0}
    bri=$(python3 -c '
import sys
try:
    print(int(float(sys.argv[1]) * 100))
except Exception:
    print("?")
' "$bri")
  else
    bri="?"
  fi
  echo "Battery ${batt:-?} | Vol ${vol}% | Bri ${bri}%"
}

show_dialog() {
  local app win tab media focus sys text

  if has_card "app"; then
    app=$(front_app)
    win=$(front_window)
    tab=$(browser_tab "$app")
  fi

  if has_card "media"; then
    media=$(media_now_playing)
  fi

  if has_card "focus"; then
    focus=$(focus_status)
  fi

  if has_card "system"; then
    sys=$(system_status)
  fi

  text=""
  if has_card "app"; then
    text+="App: ${app:-?}"
    if [ -n "$tab" ]; then
      text+=$'\n'"Tab: $tab"
    elif [ -n "$win" ]; then
      text+=$'\n'"Window: $win"
    fi
  fi

  if has_card "media"; then
    if [ -n "$text" ]; then text+=$'\n'; fi
    text+="Media: $media"
  fi

  if has_card "focus"; then
    if [ -n "$text" ]; then text+=$'\n'; fi
    text+="Focus: $focus"
  fi

  if has_card "system"; then
    if [ -n "$text" ]; then text+=$'\n'; fi
    text+="System: $sys"
  fi

  # Pass text as argv so quotes/backslashes in window titles cannot break AppleScript.
  osascript - "$text" 2>/dev/null <<'APPLESCRIPT'
on run argv
    display dialog (item 1 of argv) with title "MyIsland Context" buttons {"OK"} default button 1
end run
APPLESCRIPT
}

show_dialog
