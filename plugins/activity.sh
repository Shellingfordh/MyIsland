#!/bin/bash
# Public interface for apps: decide what the pill shows.
#
#   activity.sh set  --app "Name" [--title "text"] [--icon "🎵"] [--color 1db95b] [--duration 30]
#   activity.sh clear
#
# While an activity is active the pill shows "icon + title" in the app's colour,
# above the front-app and now-playing states (notifications still win).
# The same result can be bound to an app permanently in config.json:
#   "APPS": { "com.example.app": { "icon": "🎧", "color": "1db954", "script": "my-status-command" } }

set -u

export PATH="$HOME/.brew/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

ACT_FILE="/tmp/myisland_activity"

sanitize() {
    local s="$1"
    s=${s//|/·}
    s=${s//$'\t'/ }
    s=${s//$'\n'/ }
    s=${s//$'\r'/ }
    printf '%s' "$s"
}

refresh() {
    command -v sketchybar >/dev/null 2>&1 && sketchybar --trigger island_update 2>/dev/null
    return 0
}

cmd=${1:-""}
[ $# -gt 0 ] && shift

case "$cmd" in
    set)
        app="App"; title=""; icon="●"; color="818cf8"; duration=30
        while [ $# -gt 0 ]; do
            case "$1" in
                --app)      app="${2:-}"; shift 2 ;;
                --title)    title="${2:-}"; shift 2 ;;
                --icon)     icon="${2:-}"; shift 2 ;;
                --color)    color="${2:-}"; shift 2 ;;
                --duration) duration="${2:-30}"; shift 2 ;;
                *) echo "activity.sh: unknown option $1" >&2; exit 2 ;;
            esac
        done
        printf '%s\t%s\t%s\t%s\t%s\n' "$(( $(date +%s) + duration ))" "$(sanitize "$app")" \
            "$(printf '%s' "$color" | tr -cd '0-9a-fA-F' | cut -c1-6)" "$(sanitize "$title")" "$(sanitize "$icon")" > "$ACT_FILE"
        refresh
        ;;
    clear)
        rm -f "$ACT_FILE"
        refresh
        ;;
    *)
        sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
        exit 1
        ;;
esac
