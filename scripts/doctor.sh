#!/bin/bash
# Check the MyIsland installation and its dependencies.
set -u

export PATH="$HOME/.brew/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

DST="${MYISLAND_DIR:-$HOME/.config/sketchybar}"
LABEL="com.myisland.notifier"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DB="$HOME/Library/Group Containers/group.com.apple.usernoted/db2/db"
LEGACY_DB="$HOME/Library/Application Support/NotificationCenter/db2/db"
FAILED=0

ok()   { printf '  [ok]   %s\n' "$1"; }
warn() { printf '  [warn] %s\n' "$1"; }
fail() { printf '  [fail] %s\n' "$1"; FAILED=$((FAILED + 1)); }

echo "== System =="
ok "macOS $(sw_vers -productVersion) ($(uname -m))"

echo "== Dependencies =="
for bin in osascript curl perl; do
  if command -v "$bin" >/dev/null 2>&1; then ok "$bin found"; else fail "$bin missing"; fi
done
if command -v python3 >/dev/null 2>&1; then ok "python3 found"; else fail "python3 missing"; fi
if command -v brightness >/dev/null 2>&1; then ok "brightness found (scroll brightness works)"; else warn "brightness not found (falls back to media keys)"; fi
if command -v nightlight >/dev/null 2>&1; then ok "nightlight found (Flux menu works)"; else warn "nightlight not found (Flux menu entries will prompt to install)"; fi

echo "== sketchybar =="
if command -v sketchybar >/dev/null 2>&1; then
  ok "sketchybar found: $(command -v sketchybar)"
  if pgrep -x sketchybar >/dev/null 2>&1; then
    ok "sketchybar is running"
  else
    fail "sketchybar is not running (start it with: brew services start sketchybar)"
  fi
else
  fail "sketchybar not installed (brew install sketchybar)"
fi

echo "== Menu bar icon =="
if [ -x "$HOME/.local/bin/myisland-menubar" ]; then
  ok "myisland-menubar built"
  if pgrep -x myisland-menubar >/dev/null 2>&1; then
    ok "menu bar icon is running (real NSStatusItem, no overlay)"
  else
    fail "menu bar icon is not running (run scripts/install.sh)"
  fi
else
  warn "myisland-menubar not built (run scripts/install.sh)"
fi

echo "== Config =="
if [ -f "$DST/sketchybarrc" ]; then
  ok "$DST/sketchybarrc exists"
  if [ -x "$DST/sketchybarrc" ]; then ok "sketchybarrc is executable"; else fail "sketchybarrc is not executable (chmod +x)"; fi
else
  fail "$DST/sketchybarrc missing (run scripts/install.sh)"
fi
for f in island.sh hotness.sh context_cards.sh activity.sh notifier.sh quit.sh; do
  if [ -x "$DST/plugins/$f" ]; then
    ok "plugins/$f executable"
  else
    fail "plugins/$f missing or not executable"
  fi
done
if [ -f "$DST/config.json" ]; then
  if python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$DST/config.json" 2>/dev/null; then
    ok "config.json is valid JSON"
  else
    fail "config.json is not valid JSON"
  fi
else
  warn "config.json not present (defaults will be used)"
fi

echo "== Notifier =="
if [ -f "$PLIST" ]; then
  ok "LaunchAgent plist installed"
  if launchctl print "gui/$UID/$LABEL" >/dev/null 2>&1; then
    ok "LaunchAgent loaded"
  else
    fail "LaunchAgent not loaded (launchctl bootstrap gui/\$UID $PLIST)"
  fi
else
  warn "LaunchAgent plist not installed (run scripts/install.sh)"
fi
if [ -f "$DB" ] || [ -f "$LEGACY_DB" ]; then
  ok "notification database found"
  if python3 - "$DB" "$LEGACY_DB" <<'PY' 2>/dev/null
import sqlite3, sys
path = next((p for p in sys.argv[1:] if __import__("os").path.isfile(p)), None)
con = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
con.execute("SELECT rec_id, data FROM record LIMIT 1").fetchone()
PY
  then
    ok "notification database readable"
  else
    fail "notification database not readable (grant Full Disk Access to sketchybar / the shell)"
  fi
else
  warn "notification database not found"
fi

echo "== Permissions =="
if osascript -e 'tell application "System Events" to return name of first process' >/dev/null 2>&1; then
  ok "System Events automation allowed"
else
  fail "System Events automation denied (allow in System Settings > Privacy & Security > Automation)"
fi

echo
if [ "$FAILED" -eq 0 ]; then
  echo "All checks passed."
else
  echo "$FAILED check(s) failed."
  exit 1
fi
