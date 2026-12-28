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

## 2026-12-28 追加：授权弹窗刷屏与文字被截断

**症状**：菜单栏反复弹出辅助功能授权；App 名称尾部显示为「…」。

**原因**：
1. `observeFrontApp` 在每次前台 App 切换时调用 `AXIsProcessTrustedWithOptions(prompt:YES)`，
   等于把系统授权弹窗绑在了最高频的事件上。
2. 每次构建都用 ad-hoc 重新签名，cdhash 变化，TCC 把它当成一个新 App，
   之前给过的授权不再生效，于是每次都重新弹。
3. 标签宽度直接用 `NSAttributedString.size.width`，没算 NSTextField 内部
   text container 的留白，字段比内容窄 → 尾部截断。

**修复**：
- 不再自动弹授权，只静默 `AXIsProcessTrusted()`；菜单新增「授权辅助功能…」，
  点击直接打开系统设置对应面板。
- 文字测量加 10pt 余量，仅在达到最大宽度时才允许截断。
- 稳定签名（自签名证书固定 DR）待做；在那之前每次重新构建都需要重新授权一次，
  所以不要在已授权后无谓地重签/重启。
