# MyIsland — macOS 灵动岛 / Dynamic Island for macOS

<p align="center">
  <img src="assets/myisland-icon.png" width="128" alt="MyIsland icon" />
</p>

原生 macOS 灵动岛。菜单栏底边正中一枚玻璃胶囊，按当前状态显示前台 App、窗口标题、通知或正在播放的内容。系统菜单栏里另有一枚 MyIsland 图标。Apple Silicon 与 Intel 共用一个 Universal 包，最低系统 macOS 13。

A native Dynamic Island for macOS. A glass pill sits on the bottom edge of the menu bar and shows the frontmost app, the window title, a notification, or what is playing. A real menu bar icon sits in the system status area. One universal build covers Apple Silicon and Intel, on macOS 13 or later.

---

## 光效样张 / Glow samples

下面是按当前光效代码离线渲染的样张。实机上光晕画在胶囊后面，贴着连续圆角向外变淡。播放中的边缘高光会绕行，暂停后停住并变暗；静图只能看到某一帧。

These stills are rendered from the current glow code. On a real display the halo sits behind the pill and fades out from the continuous corner. While music is playing the rim light travels; when paused it stops and dims. A still image can only show one frame.

<p align="center">
  <img src="assets/glow-states.png" width="720" alt="MyIsland glow in app, playing, and paused states" />
</p>

普通态是较矮的胶囊，显示 App 与标题。播放和暂停会展开成两行：上面是曲名，下面是上一首、播放 / 暂停、下一首。

The compact pill shows the app and title. Playing and paused media expand to two rows: the track above, and previous, play/pause, and next below.

<p align="center">
  <img src="assets/glow-colors.png" width="720" alt="MyIsland halo colours sampled from different apps" />
</p>

光的颜色跟着当前封面或 App 图标走。换一个 App，光就换成这个图标自己的颜色，不会几个深色图标都变成同一套蓝紫。

The light follows the current cover or app icon. Switching apps changes the halo to that icon’s own colours.

<p align="center">
  <img src="assets/glow-playing.png" width="520" alt="MyIsland playing pill close-up" />
</p>

---

## 它显示什么 / What the pill shows

胶囊一次只说一件事。优先级是：

```text
通知（6 秒） > 播放会话 > 当前窗口 / 网页标题 > 前台 App 名
```

- **没有播放**：显示前台 App 图标，以及窗口或网页标题。读不到标题时显示 App 名。
- **有播放**：显示来源 App 图标和曲名；有艺人时写成「曲名 • 艺人」。切到别的 App 也不会把曲名换掉。
- **通知**：临时盖住画面 6 秒，然后回到通知出现前的状态。底下的播放会话还在。
- **暂停**：继续显示曲名和控制按钮，光效停住并变暗。满 5 分钟后回到当前 App。
- **停止或关掉播放器**：大约 1 秒内回到 App 态，不留下空的控制条。

网页、Music、Spotify、IINA、VLC、QuickTime、播客和其它播放软件走同一套规则。完整场景见 [`DISPLAY.md`](DISPLAY.md)。

The pill shows one thing at a time, in this order: a notification for 6 seconds, then a playback session, then the window or page title, then the frontmost app name. Leaving the player does not replace the track title with the new app. Pause keeps the title and controls until 5 minutes have passed. The full rules are in [`DISPLAY.md`](DISPLAY.md).

---

## 播放从哪来 / Where playback comes from

1. **系统正在播放**是主来源。一个常驻的系统 `perl` 进程订阅变化，播放、暂停、切歌、换来源时推送一次，空闲时不轮询。
2. **系统音频输出**用来判断上一个被换下的播放器是否还在出声。
3. **系统看不到时才兜底**：
   - Chromium 系浏览器正在出声，而系统没有可用会话时，才读页面。只问记住的播放标签和各窗口的当前标签，不扫全部后台标签。
   - 没有向系统登记、但属于音乐、视频或娱乐类的 App 正在出声时，显示它的窗口标题。
   - 通话、会议、游戏和短提示音不进入播放态。

两个播放器同时存在时，跟系统当前会话走。后开始的接管；它停下而前一个还在出声，就交回前一个。

System Now Playing is the main source. A long-lived system `perl` process pushes changes; the app does not poll while idle. Browser page reads happen only when Chromium is making sound and the system has no usable session. Calls, meetings, games, and short sounds stay out of media mode.

---

## 播放控制 / Playback controls

- 系统会话：胶囊上的上一首、播放 / 暂停、下一首发给系统当前会话。这三个按钮不需要辅助功能权限。
- 只靠页面探测发现的浏览器会话：只显示播放 / 暂停，直接点页面上的播放键。
- 只靠出声判断的播放器：不显示控制按钮。
- 播放中按钮显示暂停；暂停时显示播放。
- 胶囊空白处的左键单击不做事。三个控制按钮可以点。

System sessions get previous, play/pause, and next. A browser session found only by reading the page gets play/pause. A player known only because it is making sound gets no buttons. A left click on the pill body does nothing.

---

## 外观与光效 / Look and light

- 胶囊垂直中线落在系统菜单栏底边。高度按每块屏幕实测，刘海屏、外接屏和不同缩放都会重算。
- 窗口只有胶囊本身那么大，水平中心等于屏幕中点。文字变长会加宽胶囊，但不会把它顶偏。最长 460pt，超出后截断。
- 普通态高度 34pt，媒体态高度 60pt。两端半径取当前高度的一半，曲线用苹果连续圆角。两态之间大约 0.3 秒过渡，光跟着形状走。
- macOS 26 起用液态玻璃，更早的系统用背后模糊。开启「减弱透明度」时胶囊改成实色。
- 取色只在封面或 App 变化时做一次，换色用 0.6 秒过渡。
  - 颜色接近时，用邻近色慢慢转。
  - 两种主色离得开时，两侧各留一种，中间用较淡的过渡色。
  - 颜色又多又杂时，取彼此拉得开的两种主色。
  - 图标几乎没有彩色时，仍按这个 App 自己的色相给邻近色。

光效分状态：

- **播放中**：边缘高光缓慢绕行；光晕贴着外沿亮一小段，再向外变淡，大约 13pt 处消失。颜色慢慢换位，并像呼吸一样起伏。
- **暂停**：光停住，亮度降低。
- **没有播放**：保留较轻的呼吸和换色，不做绕圈高光。
- **通知**：边缘扫光一次。

开启「减弱动态效果」或机器温度偏高时，光改为静态。低电量模式仍保留这层动画，因为它只改透明度。锁屏或显示器睡眠时，动画随屏幕一起停。光晕窗口不接收点击，菜单栏照常能点。

### 取色和光晕会不会重复计算

现在只记住上一次的结果，不会把每个 App 的光效都留下来。

- 取色前先看一个键：是否媒体态、来源 App、封面路径。键没变就直接用上次的颜色。同一首歌、同一个 App 反复刷新时，不会重新扫图标。
- 光晕图也只在尺寸或颜色变了才重画。之后的呼吸和换色只改透明度。
- 切到别的 App 再切回来时，这个键对不上，就会重新取色，并重画光晕。没有按 App 保存的记录。

这台 M1 上测到的耗时：

- 图标取色：把图标缩到 48×48，扫 2304 个像素，大约 3 毫秒。这部分不重。
- 光晕重画：颜色或尺寸一变，要生成两张图，大约 0.6 到 0.7 秒。这一步在主线程上，切 App 时贵的是重画光晕。
- 同一尺寸、同一颜色再走一遍，大约 0 到 1 毫秒。

取色本身不必再加缓存。若要减少来回切换的等待，该留下来的是已经画好的光晕图，按「尺寸 + 颜色」留几份。一张大约半兆，留十来个 App 也就十几兆。当前版本还没有这份缓存。

The pill is only as large as itself, centred on the screen, with its vertical midline on the menu bar’s bottom edge. Compact height is 34 pt and media height is 60 pt. Corners use Apple’s continuous curve, with radius equal to half the current height. Colour is sampled when the cover or app changes. Reduce Motion and high thermal pressure freeze the light. Low Power Mode keeps the opacity animation.

Only the last colour key and the last halo are kept. The same app and cover skip resampling. Switching away and back samples the icon again, about 3 ms on this M1, and redraws two halo images, about 0.6 to 0.7 seconds on the main thread. A later cache, if added, should keep those halo images by size and colour. About half a megabyte each, so a dozen apps is on the order of ten megabytes. That cache is not in the current build.

---

## 操作与菜单 / Controls and menu

菜单栏图标和胶囊右键打开同一份菜单，文字跟随系统语言：

- **开机启动**：走系统登录项。勾选状态与「系统设置 → 通用 → 登录项与后台项目」一致。默认关闭。
- **授权辅助功能…**：显示当前是否已授权，并打开对应设置。未授权时胶囊继续显示 App 名，不会把提示写到胶囊上。
- **退出 MyIsland**：只退出当前进程，不改开机启动设置。

The menu bar icon and a right click on the pill open the same menu: Launch at Login, Grant Accessibility, and Quit MyIsland.

---

## 安装 / Install

需要 macOS 13 或更新版本。从源码构建时还需要 Xcode Command Line Tools 提供的 `clang`。不需要 Homebrew，也不需要 SketchyBar。

**下载 DMG**

从 [Releases](https://github.com/Shellingfordh/MyIsland/releases) 下载 `MyIsland-<version>-universal.dmg`，把 `MyIsland.app` 拖进「应用程序」，然后打开。若系统提示无法验证开发者，在访达里右键该 App，选择打开。

DMG 只安装胶囊程序。通知要另外跑仓库里的 `./scripts/install.sh`，它会登记通知监听。

**源码安装**

```bash
git clone https://github.com/Shellingfordh/MyIsland.git
cd MyIsland
./scripts/install.sh
```

`install.sh` 会编译 Universal 程序、安装到 `/Applications/MyIsland.app`、登记通知监听，并启动 App。开机自启请在菜单里自行打开。

本机若有「MyIsland Local Signing」证书，构建会用它签名，这样重新编译后辅助功能授权还能对上。没有这张证书时改用 ad-hoc 签名。分发 DMG 使用 ad-hoc，并且不附加受限权限。

自检：

```bash
./scripts/doctor.sh
```

打包：

```bash
bash scripts/package.sh
```

产出 `.build/MyIsland-<version>-universal.dmg`。版本号读自仓库根目录的 `VERSION`。

卸载通知监听和旧配置目录：

```bash
./scripts/uninstall.sh
```

这不会删除 `/Applications/MyIsland.app`。

Requires macOS 13+. Building from source also needs the Xcode Command Line Tools. Download the universal DMG from Releases, or run `./scripts/install.sh` from a clone. The DMG installs the app; notifications also need `./scripts/install.sh`. Package with `bash scripts/package.sh`.

---

## 权限 / Permissions

MyIsland 读取前台 App、窗口标题、系统正在播放信息和屏幕几何。它不联网，也不读取用户文件内容。

- **辅助功能**：读取窗口和网页标题。不给这项权限时，胶囊显示 App 名。菜单里的「授权辅助功能…」会打开设置。请从辅助功能列表加入 `/Applications/MyIsland.app`。重新编译且签名变化后，需要先移除再加回，只把开关拨一下可能仍然读不到标题。
- **完全磁盘访问**：给通知监听进程，用来读取系统通知数据库。没有这项权限时，胶囊的其它显示不受影响。

不要给临时签名附加 `com.apple.mediaremote.read`。本机实测带上这项受限权限后，Apple 芯片 Mac 会直接结束进程，而正在播放接口即使带上也不返回内容。

The app reads the frontmost app, window titles, Now Playing, and screen geometry. It does not use the network or read user files. Accessibility is only for window and page titles. Full Disk Access is only for the notification watcher.

---

## 文档 / Docs

- [`DISPLAY.md`](DISPLAY.md)：显示优先级、切 App、多播放器和光效规则。`./scripts/test.sh` 运行场景测试。
- [`README_CONFIG.md`](README_CONFIG.md)：旧版 SketchyBar 实现的配置说明，当前程序不再加载。
- [`REQUIREMENTS_v4.0.md`](REQUIREMENTS_v4.0.md)：原生胶囊的定位与窗口约束。
- [`ERROR_LOG.md`](ERROR_LOG.md)：历史问题与修复记录。
- `plugins/`、`sketchybarrc`：旧版遗留文件。`install.sh` 仍会把通知脚本放到 `~/.config/sketchybar/plugins`，但不会再启动 SketchyBar 覆盖层。

---

## 常见问题 / Troubleshooting

- **胶囊不出现**：确认 `/Applications/MyIsland.app` 存在，然后打开它。也可以执行 `pgrep -x MyIsland`。
- **只显示 App 名，不显示窗口标题**：辅助功能未生效。从列表移除 MyIsland 后，重新加入 `/Applications/MyIsland.app`。
- **没有通知**：确认已运行 `./scripts/install.sh`，并给通知监听授予完全磁盘访问。
- **菜单栏点不动**：旧的 SketchyBar 全宽窗口还在。再运行一次 `./scripts/install.sh`，或执行 `pkill -x sketchybar`。
- **Intel Mac 上图标带禁止符号**：使用当前 Release 的 Universal 包。更早的包可能把编译机器的系统版本写进了可执行文件，旧系统会拒绝启动。
- **日志**：`/tmp/myisland-app.log`。

---

## License

GPL-3.0-only (see `LICENSE`).
