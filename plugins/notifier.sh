#!/bin/bash

# MyIsland Notification Monitor — event driven, no polling.
# Waits on kqueue vnode events for the Notification Center database (and its
# WAL/journal files and parent directory, so atomic replacement is caught too),
# then reads only the newest record.
# 需要给运行本脚本的进程授予「完全磁盘访问权限」。

export PATH="$HOME/.brew/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

STATE_DIR="$HOME/.config/sketchybar/plugins"
STATE_FILE="$STATE_DIR/island_notif.json"
mkdir -p "$STATE_DIR"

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
    body = req.get("body") or ""
    if isinstance(title, bytes):
        title = title.decode("utf-8", "ignore")
    if isinstance(body, bytes):
        body = body.decode("utf-8", "ignore")
    # 只显示 App 名没信息量，把正文拼上。
    if body and body != title:
        title = f"{title}：{body}" if title else body
except Exception:
    title = ""
title = " ".join(str(title).split())
print(f"{rec_id}\t{title}")
PY
)
        id="${notif%%$'\t'*}"
        title="${notif#*$'\t'}"

        if [ -z "$last_id" ]; then
            # 首次只记录当前最新一条，不回放历史通知。
            last_id="$id"
        elif [ -n "$id" ] && [ "$id" != "$last_id" ]; then
            last_id="$id"
            if [ -n "$title" ]; then
                # 原生胶囊通过状态文件取通知（sketchybar 已停用）。
                python3 - "$STATE_FILE" "$id" "$title" <<'PY'
import json, sys, os, time
path, rec_id, title = sys.argv[1], sys.argv[2], sys.argv[3]
tmp = path + ".tmp"
with open(tmp, "w") as f:
    json.dump({"id": rec_id, "title": title, "ts": time.time()}, f, ensure_ascii=False)
os.replace(tmp, path)
PY
                # 旧版 sketchybar 仍在运行时才补发事件，避免无意义的调用失败。
                if pgrep -x sketchybar >/dev/null 2>&1; then
                    sketchybar --trigger notification_occurrence INFO="$title" 2>/dev/null || true
                fi
            fi
        fi
    fi

    # 阻塞等待文件变化；60 秒兜底唤醒一次，用于 DB 被整体替换后重新打开。
    python3 - "$DB" <<'PY'
import os, select, sys
db = sys.argv[1]
targets = [db, db + "-wal", db + "-shm", os.path.dirname(db)]
fds = []
for p in targets:
    try:
        fds.append(os.open(p, os.O_RDONLY))
    except OSError:
        pass
if not fds:
    sys.exit(0)
try:
    kq = select.kqueue()
    events = [
        select.kevent(
            fd,
            filter=select.KQ_FILTER_VNODE,
            flags=select.KQ_EV_ADD | select.KQ_EV_CLEAR,
            fflags=(select.KQ_NOTE_WRITE | select.KQ_NOTE_EXTEND |
                    select.KQ_NOTE_DELETE | select.KQ_NOTE_RENAME |
                    select.KQ_NOTE_ATTRIB | select.KQ_NOTE_LINK),
        )
        for fd in fds
    ]
    kq.control(events, 0)
    kq.control([], 1, 60)
except Exception:
    # kqueue 不可用时退化为低频轮询，避免忙等。
    import time
    time.sleep(10)
finally:
    for fd in fds:
        try:
            os.close(fd)
        except OSError:
            pass
PY
done
