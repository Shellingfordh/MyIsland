#!/bin/bash
set -euo pipefail

export PATH="$HOME/.brew/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

CACHE_FILE="/tmp/myisland_hotness_cache.json"
DEFAULT_CACHE_MINUTES=30

HOTNESS_ENABLED=${HOTNESS_ENABLED:-off}
HOTNESS_CACHE_MINUTES=${HOTNESS_CACHE_MINUTES:-$DEFAULT_CACHE_MINUTES}
HOTNESS_SOURCES=${HOTNESS_SOURCES:-"google,github"}
HOTNESS_GEO=${HOTNESS_GEO:-"US"}
HOTNESS_LIMIT=${HOTNESS_LIMIT:-5}

now_epoch() { date +%s; }

is_enabled() {
  [ "$HOTNESS_ENABLED" = "on" ]
}

cache_age_minutes() {
  if [ ! -f "$CACHE_FILE" ]; then
    echo 99999
    return
  fi
  local ts
  ts=$(python3 - <<'PY'
import json
try:
    data=json.load(open("/tmp/myisland_hotness_cache.json"))
    print(int(data.get("timestamp", 0)))
except Exception:
    print(0)
PY
  )
  if [ -z "$ts" ] || [ "$ts" -le 0 ]; then
    echo 99999
    return
  fi
  local now
  now=$(now_epoch)
  echo $(( (now - ts) / 60 ))
}

fetch_github() {
  # GitHub serves a JS-only shell to non-browser clients; send a browser UA and parse repo links.
  curl -sL --max-time 15 -A "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15" \
    "https://github.com/trending?since=daily" | \
    python3 -c '
import re, sys
html = sys.stdin.read()
limit = int(sys.argv[1])
exclude = {
    "sponsors", "trending", "apps", "topics", "collections", "login", "signup",
    "features", "enterprise", "pricing", "marketplace", "explore", "events",
    "settings", "orgs", "about", "security", "customer-stories", "solutions",
    "resources", "readme", "docs", "codespaces", "mobile", "github",
}
seen = []
for owner, repo in re.findall(r"href=\"/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)\"", html):
    if owner.lower() in exclude or repo in ("followers", "following", "repositories"):
        continue
    full = f"{owner}/{repo}"
    if full not in seen:
        seen.append(full)
for name in seen[:limit]:
    print(name)
' "$HOTNESS_LIMIT"
}

fetch_google() {
  # Use `python3 -c` (not a heredoc) so stdin stays connected to curl's output.
  curl -sL --max-time 15 "https://trends.google.com/trending/rss?geo=${HOTNESS_GEO}" | \
    python3 -c '
import sys, xml.etree.ElementTree as ET
xml = sys.stdin.read()
if not xml.strip():
    sys.exit(0)
try:
    root = ET.fromstring(xml)
except ET.ParseError:
    sys.exit(0)
limit = int(sys.argv[1])
for item in root.findall(".//item")[:limit]:
    title = (item.findtext("title") or "").strip()
    if title:
        print(title)
' "$HOTNESS_LIMIT"
}

write_cache() {
  local ts
  ts=$(now_epoch)
  WRITE_TS="$ts" WRITE_GOOGLE="$1" WRITE_GITHUB="$2" python3 - <<'PY'
import json, os
path = "/tmp/myisland_hotness_cache.json"
store = {
    "timestamp": int(os.environ.get("WRITE_TS", "0") or 0),
    "google": [line.strip() for line in os.environ.get("WRITE_GOOGLE", "").splitlines() if line.strip()],
    "github": [line.strip() for line in os.environ.get("WRITE_GITHUB", "").splitlines() if line.strip()],
}
with open(path, "w") as f:
    json.dump(store, f, ensure_ascii=True, indent=2)
PY
}

fetch_all() {
  local google github out_g out_h
  google=""
  github=""
  out_g=$(mktemp /tmp/myisland_hotness_g.XXXXXX)
  out_h=$(mktemp /tmp/myisland_hotness_h.XXXXXX)

  # Fetch both sources in parallel so a slow endpoint does not double the wait.
  if echo ",${HOTNESS_SOURCES}," | grep -qi ",google,"; then
    ( fetch_google > "$out_g" 2>/dev/null || true ) &
  fi
  if echo ",${HOTNESS_SOURCES}," | grep -qi ",github,"; then
    ( fetch_github > "$out_h" 2>/dev/null || true ) &
  fi
  wait

  google=$(cat "$out_g" 2>/dev/null || true)
  github=$(cat "$out_h" 2>/dev/null || true)
  rm -f "$out_g" "$out_h"

  if [ -z "$google" ] && [ -z "$github" ] && [ -f "$CACHE_FILE" ]; then
    # Keep old cache if fetch failed
    return
  fi

  write_cache "$google" "$github"
}

summary_text() {
  if [ ! -f "$CACHE_FILE" ]; then
    echo "(No cache yet)"
    return
  fi
  python3 - "$HOTNESS_LIMIT" <<'PY'
import json, sys, time
path = "/tmp/myisland_hotness_cache.json"
try:
    data=json.load(open(path))
except Exception:
    print("(Cache corrupted)")
    raise SystemExit(0)

limit = int(sys.argv[1])

ts=int(data.get("timestamp", 0))
if ts:
    ts_str=time.strftime("%Y-%m-%d %H:%M", time.localtime(ts))
else:
    ts_str="unknown"

google=data.get("google", [])[:limit]
github=data.get("github", [])[:limit]

print(f"Hotness (cached @ {ts_str})")
print("-------------------------")

if google:
    print("Google Trends:")
    for i, t in enumerate(google, 1):
        print(f"  {i}. {t}")
else:
    print("Google Trends: (empty)")

print("")

if github:
    print("GitHub Trending:")
    for i, t in enumerate(github, 1):
        print(f"  {i}. {t}")
else:
    print("GitHub Trending: (empty)")
PY
}

show_dialog() {
  local text
  text=$(summary_text)
  # Pass text as argv so quotes/backslashes in titles cannot break AppleScript.
  osascript - "$text" 2>/dev/null <<'APPLESCRIPT'
on run argv
    display dialog (item 1 of argv) with title "MyIsland Hotness" buttons {"OK"} default button 1
end run
APPLESCRIPT
}

main() {
  local cmd=${1:-"summary"}
  if ! is_enabled; then
    echo "Hotness is off"
    exit 0
  fi

  case "$cmd" in
    fetch)
      fetch_all
      ;;
    show)
      local age
      age=$(cache_age_minutes)
      if [ "$age" -ge "$HOTNESS_CACHE_MINUTES" ]; then
        fetch_all
      fi
      show_dialog
      ;;
    summary)
      local age
      age=$(cache_age_minutes)
      if [ "$age" -ge "$HOTNESS_CACHE_MINUTES" ]; then
        fetch_all
      fi
      summary_text
      ;;
    *)
      echo "Usage: hotness.sh [fetch|show|summary]"
      exit 1
      ;;
  esac
}

main "$@"
