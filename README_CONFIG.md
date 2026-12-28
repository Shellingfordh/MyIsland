# MyIsland（SketchyBar Island）配置与实现说明

> 安装位置：`~/.config/sketchybar`（由 `scripts/install.sh` 部署）

## 概览

MyIsland 是一个 Dynamic Island 风格的 SketchyBar 中央胶囊（item: `island`），根据前台应用 / 浏览器 / 音乐播放 / 通知 / 系统控制动态切换文案、图标与流光边框，并提供 Drop Box、Context Cards 与 Hotness Tray（点击弹出菜单已移除，部分功能暂无入口）。

- 布局与事件绑定：`sketchybarrc`
- 状态采集与渲染：`plugins/island.sh`
- 通知监听：`plugins/notifier.sh`（LaunchAgent 常驻）
- 热度数据：`plugins/hotness.sh`
- 上下文卡片：`plugins/context_cards.sh`
- Drop Box 轮询：`plugins/drop_watch.sh`
- 退出：系统菜单栏中的 MyIsland 图标是原生 `NSStatusItem`，与胶囊一起由同一个原生程序提供（源码 `app/MyIsland.m`，`app/build.sh` 编译到 `~/.local/bin/myisland`，由 LaunchAgent `com.myisland.app` 拉起）。选择「退出 MyIsland」后运行 `plugins/quit.sh`：卸载并禁用 notifier 与 app LaunchAgent，并停掉残留的 sketchybar 覆盖层。重新运行 `scripts/install.sh` 会重新启用两者。
- 早期版本曾用 sketchybar 的 `island_menu` / `island_quit` 覆盖层图标，已移除：覆盖层压在系统菜单栏上会挡住真实状态图标的点击。同理，胶囊本身也不再由 sketchybar 绘制——它的 bar 是一条全宽置顶窗口，会吞掉整个菜单栏的点按；现在胶囊是独立的原生 `NSPanel`，窗口只有胶囊那么大。
- 胶囊定位：`menuBarHeight = NSMaxY(screen.frame) - NSMaxY(screen.visibleFrame)`（自动适配刘海屏与不同缩放），胶囊的**垂直中线**对齐 `NSMaxY(screen.frame) - menuBarHeight`，即系统菜单栏底边；水平居中于该屏幕。每次换屏/切换前台 App 都会重算。
- 安装 / 卸载 / 自检 / 静态检查：`scripts/install.sh`、`scripts/uninstall.sh`、`scripts/doctor.sh`、`scripts/check.sh`

## 目录结构

```
~/.config/sketchybar/
├─ sketchybarrc              # 主配置入口
├─ config.json               # 可选：热度 / 上下文开关（config.example.json）
├─ userconfig.sh             # 可选：位置、尺寸覆盖（userconfig.example.sh）
└─ plugins/
   ├─ island.sh              # 状态采集 + 渲染 + 交互
   ├─ hotness.sh             # Google Trends + GitHub Trending 抓取与缓存
   ├─ context_cards.sh       # 上下文卡片对话框
   ├─ drop_watch.sh          # 投递目录轮询
   └─ notifier.sh            # 通知中心数据库监听
```

## 启动入口与事件

`sketchybarrc`：

1. 读取 `userconfig.sh` 覆盖项
2. 计算机型参数：`MODEL_NAME`、`ARCH`、`HAS_NOTCH`（`ioreg -n AppleType6Display` 内置显示器判断）、`CHECK_TOP_OCCUPIED`（`System Events` 进程名正则 `notch|island|dynamic|nook`）
3. 计算 `BAR_HEIGHT`、`ISLAND_BG_HEIGHT`、`CORNER_RADIUS`、`ISLAND_Y_OFFSET`
4. 配置透明顶栏，添加 item：`glass`（玻璃层）、`island`（胶囊）、`island_drop_watch`（投递监听）
5. 订阅事件：`front_app_switched`、`display_change`、`space_change`、`system_woke`、`mouse.clicked`、`mouse.scrolled`、`volume_change`、`brightness_change`、`notification_occurrence`、`island_update`

事件流：

1. SketchyBar 按 `update_freq`（island 为 2 秒）或事件触发 `island.sh`
2. `island.sh` 采集状态并 `sketchybar --set` 渲染
3. `notifier.sh` 轮询通知数据库，触发 `notification_occurrence`
4. `drop_watch.sh`（`update_freq=1`）轮询投递目录，搬运文件并触发 `island_update`

## 核心脚本

### `plugins/island.sh`

- 权限引导：首次运行触发一次 `System Events` 调用，写 `/tmp/sketchybar_island_auth_done`
- 流光色引擎：`RAINBOW` 24 色库、`generate_stream()`、`get_app_color()`
- 状态采集 `get_info`（优先级 CTRL > NOTIF > PLAY > FOCUS > IDLE）：
  - 控制态缓存 `/tmp/sketchybar_island_ctrl`（2 秒有效）
  - 全局播放检测（Spotify / Apple Music，先用 `pgrep` 过滤）
  - 通知缓存 `/tmp/sketchybar_island_notif`（5 秒有效）
  - 前台应用 / 浏览器标签 / 播放器检测（`System Events`）
  - App Emoji 与 Bundle ID 映射表
- 交互：
  - 单击 / 右键：无动作（弹出菜单已移除）
  - 双击：Launchpad
  - 滚轮：音量；Shift + 滚轮：亮度
  - `volume_change` / `brightness_change`：更新控制缓存并触发 `island_update`
- 渲染：`COMMON_ARGS` 统一属性，`--animate sin` 边框流光

> 注意：`update_freq=2` 是为了驱动边框流光动画；每次 tick 会调用若干 `osascript`。若在意 CPU，可在 `sketchybarrc` 调大 `update_freq`（动画变慢）。

临时文件：

- `/tmp/sketchybar_island_state`：上一状态
- `/tmp/sketchybar_island_state_v2`：状态切换优先级缓存
- `/tmp/sketchybar_island_ctrl`：音量/亮度等控制提示
- `/tmp/sketchybar_island_notif`：通知缓存
- `/tmp/sketchybar_island_auth_done`：权限标记

### `plugins/hotness.sh`

- 命令：`fetch` / `show` / `summary`；`HOTNESS_ENABLED=off` 时直接退出
- Google Trends：`https://trends.google.com/trending/rss?geo=${HOTNESS_GEO}`
- GitHub Trending：`https://github.com/trending?since=daily`（浏览器 UA + 链接解析）
- 两个来源并行抓取，`curl --max-time 15`
- 缓存：`/tmp/myisland_hotness_cache.json`，`HOTNESS_CACHE_MINUTES` 控制有效期，抓取失败保留旧缓存

### `plugins/context_cards.sh`

- 卡片项由 `CONTEXT_CARDS` 控制：`app,media,focus,system`
- Focus 状态读取 `~/Library/DoNotDisturb/DB/Assertions.json`
- 结果通过 `osascript` argv 传入显示对话框

### `plugins/drop_watch.sh`

- 投递目录：`USER_DROP_DIR` 或 `~/Downloads/MyIslandDrop`
- 目标：`/tmp/sketchybar_drop_target`（`downloads` / `desktop` / `clipboard` / `airdrop`）
- 用 `mtime|path` 作为已处理键，可一次处理同一秒落入的多个文件；首次运行只记录已有文件，不搬运
- 移动到 Downloads/Desktop 时遇同名文件自动追加 ` (1)`、` (2)`；`clipboard` 复制文件内容

### `plugins/notifier.sh`

- 数据库：`~/Library/Group Containers/group.com.apple.usernoted/db2/db`（旧系统回退到 `~/Library/Application Support/NotificationCenter/db2/db`）
- `record.data` 是二进制 plist，标题取 `req.titl`
- 首次轮询只记录最新 `rec_id` 不触发；之后有新记录时 `sketchybar --trigger notification_occurrence INFO="$title"`
- 轮询间隔 2 秒；由 `scripts/install.sh` 安装的 LaunchAgent `com.myisland.notifier` 启动
- 需要给运行进程授予「完全磁盘访问权限」才能读取数据库

## 运行依赖

- macOS 12+（建议 13+），Intel / Apple Silicon
- SketchyBar（`brew tap FelixKratz/formulae && brew install sketchybar`）
- `osascript`（System Events 自动化权限）、`curl`、`perl`、`python3`
- 可选：`brightness`（滚轮亮度）、`nightlight`（Flux，目前无入口）

## 已知限制

- 顶部占用检测依赖进程名正则，可能误判或漏判
- 亮度调节依赖 `brightness` CLI；没有时回退到媒体键模拟
- Flux 依赖 `nightlight` CLI；菜单移除后暂无触发入口
- 通知监听依赖通知数据库结构与「完全磁盘访问权限」，系统升级后可能变化
