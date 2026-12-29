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


## 2026-12-28 追加：ad-hoc 签名导致辅助功能授权反复失效

**症状**：每次重新构建后，系统设置里 MyIsland 的辅助功能授权消失，需要重新勾选；
窗口标题读取返回 null（`windowTitle=(null)`）。

**原因**：`codesign --sign -` 是 ad-hoc 签名，designated requirement 绑定的是 cdhash。
任何一次重新编译都会改变 cdhash，TCC 视为全新 App，之前的授权作废。

**修复**：使用固定自签名证书签名。

```bash
# 证书与私钥存放于 ~/.myisland-signing（不入库）
openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
  -keyout key.pem -out cert.pem -subj "/CN=MyIsland Local Signing" \
  -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=critical,codeSigning"
openssl pkcs12 -export -out cert.p12 -inkey key.pem -in cert.pem -passout pass:myisland
security import cert.p12 -k ~/Library/Keychains/login.keychain-db -P myisland -T /usr/bin/codesign -A
security add-trusted-cert -r trustRoot -p codeSign \
  -k ~/Library/Keychains/login.keychain-db cert.pem
```

`app/build.sh` 会优先使用该证书签名，降级时才回到 ad-hoc。验证：

```text
designated => identifier "com.myisland.app" and certificate leaf = H"a2b91847…"
```

指定要求基于证书而非 cdhash，之后重新构建不再需要重新授权（只需授权一次）。

## 2026-12-28 追加：媒体态卡死与按钮无响应

**媒体态卡死**：v4.4.1 只在检测到播放时置真，没有可靠清除路径，播过一次视频后所有 App 都带控制条。
改为每次刷新重算「当前有输出 或 距最后一次输出不足 60 秒」，并为宽限期结束安排一次性复查。

**按钮无响应**：`CGEventPost` 合成媒体键需要辅助功能信任，MyIsland 没有，事件被丢弃。
改为优先 `MRMediaRemoteSendCommand`（发送不需要该权限），失败才退回媒体键；
按钮实现 `acceptsFirstMouse`，非激活面板首击也生效。

## 2026-12-29 追加：Chrome 播 Spotify 拿不到播放状态

**症状**：Chrome 打开 Spotify Web Player 并播放时，胶囊不进入媒体态，播放/暂停图标也不跟页面对齐。

**原因**：v4.9.3 起媒体态只信页面 JS。探测脚本只查 `document.querySelectorAll('video,audio')`。
Spotify 网页播放器没有这两个元素（实测 `querySelectorAll` 长度为 0），脚本恒返回 `N`，
于是 `pageMediaState=0`，即使 Chrome 窗口标题已经带 `Audio playing`、CoreAudio 也显示在出声。
曲目页标题通常是「歌名 • 艺人」，也不含 `spotify`，标题通道同样接不住。

**修复**：探测同时扫 open shadow root；没有媒体元素时改读
`[data-testid=control-button-playpause]` / `.ytp-play-button` 的 aria-label 或 title。
窗口标题含 `Audio playing` 时保持轮询。不要把页面上所有「Play xxx」按钮当成播放态。

## 2026-12-29 追加：播放中切走 App 后看不到在播什么

**症状**：Chrome 正在播 Spotify，切到 Cursor 等其他应用后，胶囊不再显示曲名。

**原因**：媒体态文案用的是**前台**窗口标题。一切走，标题就变成当前 App；这次 ad-hoc 重编后辅助功能授权对不上新 cdhash，前台标题直接变成 null，媒体态只能退化成 Helper 进程名。探测超时被杀掉时 stdout 为空，还会把已信任的播放状态清掉。

**修复**：探测 AppleScript 在返回 P/S 时附带对应标签标题，媒体态只显示这份 `mediaTitle`，不跟前台窗口走。超时不再把 `browserStateTrusted` 打回 NO。
Chrome 的 `tell` 块里 `tab` 是标签对象不是制表符，必须写 `ASCII character 9`，否则会拼成 `Ptab歌名`，解析失败，媒体态标题又丢了。

## 2026-12-29 追加：播放会话不能跟前台窗口/当前标签走

**症状**：切到别的 App 后曲名丢失或变成 `Spotify MiniPlayer`；在同一窗口切到其他标签后，媒体态也可能被当前标签的 `N` 清掉。

**原因**：探测只问各窗口当前标签，曲名取 Chrome 窗口标题。播放页一旦不是该窗口前台标签，或弹出 MiniPlayer，会话和标题都会漂。v4.9.4 还规定暂停后切走就收起，和「正在听什么要一直看得到」冲突。

**修复**：记住播放中的 Chrome window/tab id，先问这个标签。曲名优先读 Spotify 正在播放条，否则用 `document.title`；丢掉 MiniPlayer / New tab / `Spotify - Web Player…` 这类壳标题。暂停后 Spotify 会把 `document.title` 改成站点名，这时要继续显示上一首曲名。正在播放或暂停未满 5 分钟，切 App 都保持曲名和控制条。不要扫全部后台标签。

## 2026-12-29 追加：显示规则不能只绑 Chrome 网页播放

**症状**：规则和探测都围着 Spotify / YouTube 网页；Chrome 开着时，Music、IINA 等其它播放器会被页面 `N` 挡住。媒体态圆角仍按半高胶囊算，展开后两端过圆。

**修复**：会话按系统 Now Playing 优先，其次系统音频来源，再落到各播放器适配。显示规则写成 `DISPLAY.md`。媒体态改用 `kCACornerCurveContinuous` 和展开半径；描边颜色只在曲目或来源变化时从封面 / 图标取样。

## 2026-12-29 追加：展开态圆角和系统 Now Playing 仍不对

**症状**：带播放控制时胶囊两端不够圆；显示仍容易被理解成只适配网页。本机直接读 Now Playing 为空。

**原因**：媒体态被改成固定 22pt 圆角，没有按苹果算法把半径夹到高度一半。第三方进程读 MediaRemote 在 macOS 15.4+ 返回空。

**修复**：圆角按 `min(高/2, 宽/2, 高/2)` 做连续曲线，内层同心。Now Playing 改由 `/usr/bin/perl` 加载助手读取。系统会话在播时优先；它暂停但另有进程出声时，显示正在出声的来源。可脚本化播放器不写死名单。

## 2026-12-29 追加：Spotify 网页播放器出现暂停的 video 后状态反了

**症状**：Chrome 里 Spotify 正在播，控制钮 aria-label 是 `Pause`，胶囊却显示播放三角，日志 `page state=S`、`playing=0`。

**原因**：页面上现在有多段暂停的 `video`。探测先看最长媒体元素，全部暂停就返回 `S`，不再读播放键。系统 Now Playing 客户端此时还停在另一个已暂停的播放器上，原生暂停态又把播放键按回去。

**修复**：任一媒体元素正在播放才判 `P`；否则先读播放 / 暂停键，没有按键时才把暂停媒体当成暂停。浏览器正在播或 Chrome 正在出声时，不拿暂停的系统客户端去改播放键。点胶囊按钮时，若媒体元素都没在播，改为点页面上的播放键。

## 2026-12-29 追加：关掉 Spotify 页面后控制条还在

**症状**：Spotify 播放页关掉后，胶囊仍显示刚才的歌名和控制条，切 App 也不变。

**原因**：Now Playing 助手进程卡住后，探测标记一直为忙，系统会话停在关闭前的播放态。同时当前知乎首页有两段暂停视频，探测返回 `S`，被当成还在暂停的播放会话。

**修复**：助手超时就结束并允许下次再读。其它窗口的当前标签只有正在播放才接手；知乎这类只有暂停视频的页面返回 V，不当成播放会话。播放页关掉后清掉浏览器曲名。系统随后如果只报另一个并未出声、也不是刚才那个会话的暂停客户端，不重新占住胶囊。

## 2026-12-29 追加：空闲时也在不停起探测进程

**症状**：没有任何播放时，10 秒内仍启动 perl、Chrome 探测、IINA 探测共十余次；IINA 探测每次都报语法错误。

**原因**：4.9.11 为了在浏览器开着时发现新会话，加了 1.5 秒常驻探测。Now Playing、页面状态、原生播放器、音频输出各自改显示，状态变量互相覆盖。

**修复**：改为一个常驻 perl 进程订阅系统 Now Playing 通知，只在变化时推送。所有来源交给一个裁决函数。页面探测只在浏览器出声而系统看不到时运行。出声兜底只认音乐 / 视频类 App。

## 2026-12-29 追加：重编后 Chrome 标签名消失，光晕太细

**症状**：胶囊只显示 App 名，不显示 Chrome 当前标签。播放时的流光几乎看不出来。

**原因**：ad-hoc 重编改变签名，辅助功能授权对当前构建失效，窗口标题读成空。光晕被画成很窄的一圈，开启「减弱透明度」时还被关掉。

**修复**：未授权时胶囊提示重新授权，并在启动时弹出一次系统提示。光晕改成胶囊外约 11pt 的渐变模糊圈，只在尺寸或颜色变化时生成一次。
