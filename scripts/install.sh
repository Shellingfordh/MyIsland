#!/bin/bash
# Install MyIsland into ~/.config/sketchybar and (optionally) start the notifier LaunchAgent.
set -euo pipefail

export PATH="$HOME/.local/bin:$HOME/.brew/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

SRC="$(cd "$(dirname "$0")/.." && pwd)"
DST="${MYISLAND_DIR:-$HOME/.config/sketchybar}"
LABEL="com.myisland.notifier"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="/tmp/myisland-notifier.log"
NO_NOTIFIER=0

for arg in "$@"; do
  case "$arg" in
    --no-notifier) NO_NOTIFIER=1 ;;
    -h|--help)
      echo "Usage: scripts/install.sh [--no-notifier]"
      exit 0
      ;;
  esac
done

echo "==> Installing MyIsland from $SRC to $DST"

if [ -e "$DST" ]; then
  if [ -f "$DST/sketchybarrc" ]; then
    # Already a MyIsland install: update code in place and keep userconfig.sh / config.json.
    echo "==> Updating existing MyIsland config in place (userconfig.sh / config.json kept)"
  else
    BACKUP="${DST}.backup-$(date +%Y%m%d-%H%M%S)"
    echo "==> Backing up existing non-MyIsland config to $BACKUP"
    mv "$DST" "$BACKUP"
  fi
fi

mkdir -p "$DST/plugins" "$DST/assets"
cp "$SRC/sketchybarrc" "$DST/sketchybarrc"
cp "$SRC"/assets/myisland-icon.png "$DST/assets/" 2>/dev/null || true
cp "$SRC"/plugins/*.sh "$DST/plugins/"
chmod +x "$DST/sketchybarrc" "$DST"/plugins/*.sh

# Copy example configs only when the user has none yet.
for pair in "userconfig.example.sh:userconfig.sh" "config.example.json:config.json"; do
  ex="${pair%%:*}"; target="${pair##*:}"
  if [ -f "$SRC/$ex" ] && [ ! -f "$DST/$target" ]; then
    cp "$SRC/$ex" "$DST/$target"
    echo "==> Created $DST/$target from $ex"
  fi
done

if [ "$NO_NOTIFIER" -eq 0 ]; then
  echo "==> Installing notifier LaunchAgent ($LABEL)"
  mkdir -p "$HOME/Library/LaunchAgents"
  cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>$DST/plugins/notifier.sh</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
  <string>$LOG</string>
  <key>StandardErrorPath</key>
  <string>$LOG</string>
</dict>
</plist>
EOF
  launchctl enable "gui/$UID/$LABEL" 2>/dev/null || true
  launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true
  launchctl bootstrap "gui/$UID" "$PLIST"
  launchctl kickstart -k "gui/$UID/$LABEL" 2>/dev/null || true
else
  echo "==> Skipping notifier LaunchAgent (--no-notifier)"
fi

if command -v sketchybar >/dev/null 2>&1; then
  if pgrep -x sketchybar >/dev/null 2>&1; then
    echo "==> Reloading sketchybar"
    sketchybar --reload || true
  elif command -v brew >/dev/null 2>&1; then
    # Also registers it to start at login; "Quit MyIsland" undoes this again.
    echo "==> Starting sketchybar (brew services)"
    brew services start sketchybar || true
  else
    # No Homebrew on this machine: run sketchybar through a LaunchAgent instead,
    # so it survives the shell that started it and comes back after login.
    BAR_LABEL="com.myisland.sketchybar"
    BAR_PLIST="$HOME/Library/LaunchAgents/$BAR_LABEL.plist"
    BAR_BIN="$(command -v sketchybar)"
    echo "==> Starting sketchybar via LaunchAgent ($BAR_LABEL)"
    cat > "$BAR_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$BAR_LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$BAR_BIN</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <false/>
  <key>StandardOutPath</key>
  <string>/tmp/myisland-sketchybar.log</string>
  <key>StandardErrorPath</key>
  <string>/tmp/myisland-sketchybar.log</string>
</dict>
</plist>
EOF
    launchctl bootout "gui/$UID/$BAR_LABEL" 2>/dev/null || true
    launchctl bootstrap "gui/$UID" "$BAR_PLIST"
  fi
else
  echo "==> sketchybar not found. Install it with: brew install sketchybar"
  echo "    (sketchybar needs Accessibility permission to draw the menu bar)"
fi

# --- Real menu bar icon (NSStatusItem), replaces the old sketchybar overlay ---
MENU_LABEL="com.myisland.menubar"
MENU_PLIST="$HOME/Library/LaunchAgents/$MENU_LABEL.plist"
if command -v clang >/dev/null 2>&1; then
  echo "==> Building menu bar icon"
  bash "$SRC/menubar/build.sh"
  cat > "$MENU_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$MENU_LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$HOME/.local/bin/myisland-menubar</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <false/>
</dict>
</plist>
EOF
  launchctl enable "gui/$UID/$MENU_LABEL" 2>/dev/null || true
  launchctl bootout "gui/$UID/$MENU_LABEL" 2>/dev/null || true
  launchctl bootstrap "gui/$UID" "$MENU_PLIST"
else
  echo "==> clang not found, skipping menu bar icon (install Xcode Command Line Tools)"
fi

echo "==> Done. Run scripts/doctor.sh to verify the setup."