#!/bin/bash
# Remove MyIsland from ~/.config/sketchybar and unload the notifier LaunchAgent.
set -euo pipefail

DST="${MYISLAND_DIR:-$HOME/.config/sketchybar}"
LABEL="com.myisland.notifier"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

echo "==> Stopping notifier LaunchAgent"
launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true
rm -f "$PLIST"

if [ -d "$DST" ]; then
  if [ -f "$DST/sketchybarrc" ]; then
    rm -rf "$DST"
    echo "==> Removed $DST"
  else
    echo "==> $DST does not look like a MyIsland install (no sketchybarrc); left untouched"
  fi
else
  echo "==> $DST not found"
fi

if command -v sketchybar >/dev/null 2>&1 && pgrep -x sketchybar >/dev/null 2>&1; then
  echo "==> Reloading sketchybar with an empty config"
  sketchybar --reload || true
fi

echo "==> Done. sketchybar itself was not uninstalled; remove it with: brew uninstall sketchybar"
