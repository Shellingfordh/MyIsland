#!/bin/bash

# MyIsland Notification Monitor
# 监听 macOS 通知中心数据库，新通知到达时触发 notification_occurrence 事件。
# 需要给运行本脚本的进程（sketchybar / 终端）授予「完全磁盘访问权限」。

export PATH="$HOME/.brew/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

DB="$HOME/Library/Group Containers/group.com.apple.usernoted/db2/db"
LEGACY_DB="$HOME/Library/Application Support/NotificationCenter/db2/db"
[ -f "$DB" ] || DB="$LEGACY_DB"

last_id=""

while true; do
    if [ -f "$DB" ]; then
        # record.data 是二进制 plist，标题在 req.titl 里。
        notif=$(python3 - "$DB" 2>/dev/null <<'PY'
import plistlib, sqlite3, sys
db = sys.argv[1]
try:
    con = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
    row = con.execute(
        "SELECT rec_id, data FROM record ORDER BY delivered_date DESC LIMIT 1"
    ).fetchone()
except Exception:
    sys.exit(0)
if not row:
    sys.exit(0)
rec_id, data = row
title = ""
try:
    pl = plistlib.loads(data)
    req = pl.get("req") or {}
    title = req.get("titl") or pl.get("titl") or ""
    if isinstance(title, bytes):
        title = title.decode("utf-8", "ignore")
except Exception:
    title = ""
title = " ".join(str(title).split())
print(f"{rec_id}\t{title}")
PY
)
        id="${notif%%$'\t'*}"
        title="${notif#*$'\t'}"

        if [ -z "$last_id" ]; then
            # First poll: remember the current newest record without firing.
            last_id="$id"
        elif [ -n "$id" ] && [ "$id" != "$last_id" ]; then
            # Mark seen even when the title is empty, so we do not replay it later.
            if [ -n "$title" ]; then
                sketchybar --trigger notification_occurrence INFO="$title"
            fi
            last_id="$id"
        fi
    fi

    sleep 2
done
