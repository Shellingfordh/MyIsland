#!/bin/bash
# Quit MyIsland for good until scripts/install.sh is run again:
#   - unload the notifier LaunchAgent and keep it from starting at login
#   - stop sketchybar (via brew services when brew manages it) so KeepAlive does not restart it
# sketchybar kills its own child processes when it exits, so the real work runs in a detached subshell.
export PATH="$HOME/.brew/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

(
  sleep 0.3
  U=$(id -u)
  LOG="/tmp/myisland-quit.log"
  {
    launchctl bootout "gui/$U/com.myisland.notifier" 2>/dev/null
    launchctl disable "gui/$U/com.myisland.notifier" 2>/dev/null
    launchctl bootout "gui/$U/com.myisland.app" 2>/dev/null
    launchctl disable "gui/$U/com.myisland.app" 2>/dev/null
    launchctl bootout "gui/$U/com.myisland.menubar" 2>/dev/null
    launchctl disable "gui/$U/com.myisland.menubar" 2>/dev/null
    pkill -x myisland 2>/dev/null
    pkill -x myisland-menubar 2>/dev/null
    launchctl bootout "gui/$U/com.myisland.sketchybar" 2>/dev/null
    if launchctl print "gui/$U/sh.brew.sketchybar" >/dev/null 2>&1; then
      if command -v brew >/dev/null 2>&1; then
        brew services stop sketchybar
      fi
      launchctl bootout "gui/$U/sh.brew.sketchybar" 2>/dev/null
    fi
    pkill -x sketchybar 2>/dev/null
    pkill -f "/plugins/notifier.sh" 2>/dev/null
  } >>"$LOG" 2>&1
) >/dev/null 2>&1 &

exit 0
