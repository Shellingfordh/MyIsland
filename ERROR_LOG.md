# Sketchybar Island Error Log

## 2026-12-28 (pill invisible / offscreen)
- **架构问题（最严重）**：sketchybar 的 bar 是全宽、`topmost=on` 的置顶窗口，height=56 时正好盖住系统菜单栏，导致整个菜单栏点不动；`island_menu` 覆盖层图标也压在菜单栏上。修复：胶囊与菜单栏图标都改为原生 AppKit 实现（`app/MyIsland.m`），胶囊是只有自身大小的 `NSPanel`，菜单栏图标是真正的 `NSStatusItem`，sketchybar 覆盖层整体停用。
- 菜单位图标不再使用 `assets/myisland-icon.png`（位图带白边），改为 `NSBezierPath` 矢量绘制的 template 图标，自动适配深浅菜单栏。
- `sketchybarrc`: `ignore_mouse=on` is not a valid bar property in sketchybar 2.24.1; the whole `--bar` call was rejected (`[!] Background: Invalid property 'ignore_mouse'`), so bar height/position never applied. Removed.
- `plugins/island.sh` `apply_offsets()`: `sketchybar --set island display=<CGDirectDisplayID>` pushed the item window offscreen. Symptom: `--query island` shows `bounding_rects origin = [-9999, -9999]` while a freshly added center item gets a real origin. Reproduced on a test item, then fixed by dropping the per-display `display=` loop and keeping only `y_offset` offsets.
- Install: `~/.brew/bin` is not on the default PATH, so `command -v brew` fails in plain shells even though Homebrew is installed there. `scripts/install.sh` now also prepends `$HOME/.local/bin`, and falls back to a `com.myisland.sketchybar` LaunchAgent when brew is absent.

## 2026-03-12
- sketchybarrc: missing line continuation after `script="$HOME/.config/sketchybar/plugins/island.sh"` caused malformed `sketchybar --set` command. Detected before edits and fixed in this change set.

## 2026-03-12 (v1.2 edits)
- Fixed broken quoting in `osascript` calls inside `plugins/island.sh` (prompt dialog and notification) after adding Agent settings and OpenAI dispatch.

## 2026-03-12 (DMG installer)
- DMG installer used wrong config path (`MyIsland.app/config` instead of DMG root `config`). Fixed by computing DMG root in installer script.
- `launchctl load` failed with I/O error. Switched to `launchctl bootstrap gui/$UID` + `kickstart`.
- Installer failed to overwrite existing binary due to read-only permissions. Added `rm -f "$BIN_DST"` before copy.
