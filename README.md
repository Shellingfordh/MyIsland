# MyIsland — macOS 灵动岛 / Dynamic Island for macOS

<p align="center">
  <img src="assets/myisland-icon.png" width="128" alt="MyIsland icon" />
</p>

**中文 | English**

一句话：原生 macOS 灵动岛。菜单栏底边正中一枚玻璃胶囊，显示当前前台 App 的图标与名称；系统菜单栏里还有一枚真正的 MyIsland 状态图标。Apple Silicon 与 Intel 双架构通用。

A native Dynamic Island for macOS: a glass pill centred on the menu bar's bottom edge showing the frontmost app, plus a real `NSStatusItem` in the system menu bar. Universal binary for Apple Silicon and Intel.

---

## v4.0：改为原生实现 / Native since v4.0

4.0 之前基于 SketchyBar。已弃用，原因是结构性的：

- SketchyBar 的 bar 是一条**全宽、置顶**的窗口，会压住系统菜单栏，导致菜单栏点不动。
- 覆盖层图标会挡住系统状态图标的点击。
- 窗口位置曾被子进程错误地设为屏幕外（`display=` 误用）。

现在胶囊是一个只有自身大小的原生 `NSPanel`，菜单栏图标是真正的 `NSStatusItem`，不再有任何覆盖层。

Before v4.0 MyIsland ran on SketchyBar. That approach was retired: its full-width topmost bar covered the system menu bar and swallowed clicks. The pill is now a small native `NSPanel` and the menu bar icon a real `NSStatusItem`.

---

## 特性 / Highlights

- **精确定位**：胶囊垂直中线 = 系统菜单栏底边；按每台屏幕实测菜单栏高度计算（`NSMaxY(frame) - NSMaxY(visibleFrame)`），刘海屏、外接屏、不同缩放自动适配。
- **居中排版**：App 图标作为附件嵌入文字，与名称构成同一段内容，用 AutoLayout 整体居中，不分别用像素偏移。
- **原生玻璃**：`NSVisualEffectView` 真实模糊材质 + 品牌渐变细描边。
- **真实 Logo**：菜单栏与 App 图标使用发布包中的正式 logo（`assets/myisland-icon.icns`），自动裁掉白边。
- **不干扰系统**：窗口只覆盖胶囊自身，菜单栏其余区域点击不受影响。
- **Universal**：arm64 + x86_64 单二进制。

---

## 安装 / Install

**方式一：下载 DMG（推荐）**

从 [Releases](../../releases) 下载 `MyIsland-<version>-universal.dmg`，把 `MyIsland.app` 拖进 `/Applications`，然后运行安装脚本注册开机自启：

```bash
cd /path/to/MyIsland        # 仓库目录
./scripts/install.sh
```

**方式二：源码构建**

```bash
git clone https://github.com/Shellingfordh/MyIsland.git
cd MyIsland
./scripts/install.sh        # 编译 universal 二进制 → 安装到 /Applications → 注册 LaunchAgent
```

依赖：macOS 13+，Xcode Command Line Tools（提供 `clang`）。**不需要 Homebrew，不需要 SketchyBar。** 构建脚本优先使用固定自签名证书签名（避免每次重建丢失辅助功能授权），证书不存在时退回 ad-hoc。 安装脚本只负责编译、放入 `/Applications` 并启动；开机自启由 App 内菜单注册，不再写 LaunchAgent。

自检：

```bash
./scripts/doctor.sh
```

打包发行版：

```bash
./scripts/package.sh 4.0.0  # 产出 .build/MyIsland-4.0.0-universal.dmg
```

---

## 操作 / Controls

- **胶囊**：显示当前前台 App 的图标与名称，随切换即时更新。
- **显示内容优先级**：通知（6 秒）> 正在播放（有音频输出）> 当前窗口 / 网页标题 > 前台 App 名。
- **两种外观**：普通内容 = App 图标 + 文字的玻璃胶囊；媒体模式 = 封面（若系统提供）+ 文字 + 上一首 / 播放暂停 / 下一首三个实体按钮。
- **媒体控制自动出现**：只要有进程在输出声音，**或**当前窗口是媒体页面（YouTube / Bilibili / Netflix / Spotify / 网易云等），胶囊自动切换为两行形态——上行是来源图标 + 标题，下行是居中的 ⏮ ⏯ ⏭。静音与暂停同样生效，切换前台应用也不打断；音频停止后保留 60 秒宽限期。
- 播放/暂停按钮图标随真实状态切换（播放中显示暂停图标，暂停时显示播放图标），不依赖被系统限制的 Now Playing 元数据。
- 胶囊本身不响应点击，只有三个控制按钮响应。
- **系统 Now Playing 不可用**：macOS 15.4 之后该接口对第三方恒返回空（实测 Chrome 播放 YouTube 时 `isPlaying=0`、无任何键值），加 entitlement 也无效，故改用上面两条通道判断。
- 控制按钮发送系统媒体键（IOKit HID play/next/previous），不需要 MediaRemote 读取权限。
- 说明：macOS 15.4+ 限制了第三方读取系统 Now Playing 元数据；封面与曲名若取不到，就显示当前窗口 / 网页标题（YouTube 页面标题即视频标题）。
- **居中保证**：每次内容变化都重新测量文字、重算窗口位置，窗口中心始终等于屏幕中点，文字变长不会把胶囊顶偏。
- **通知**：整条链路是文件事件驱动，没有轮询。
- **菜单栏 MyIsland 图标 / 胶囊右键**：
  - 「开机启动 / Launch at Login」：走 `SMAppService`，勾选状态与「系统设置 → 通用 → 登录项与后台项目」完全一致；默认不勾选，需要时自己打开。
  - 「退出 MyIsland / Quit MyIsland」：只退出当前进程，不改动开机启动设置（与系统其他 App 行为一致）。
  - 菜单文字跟随系统语言（中文 / English）。
- **卸载**：`./scripts/uninstall.sh`。

---

## 配置与文档 / Configuration & Docs

- `README_CONFIG.md`：定位算法、结构、退出流程的实现细节。
- `REQUIREMENTS_v4.0.md`：当前版本需求与边界。
- `ERROR_LOG.md`：历史问题与修复记录。
- `plugins/`、`sketchybarrc`：**旧版 SketchyBar 实现的遗留文件**，当前版本不再加载，保留供参考与后续功能迁移。

---

## 隐私与安全 / Privacy & Safety

读取前台 App 信息、当前窗口标题（需辅助功能权限）、系统正在播放信息（MediaRemote）与屏幕几何，不联网、不读取用户文件内容、不做任何隐式自动化。

**需要的权限**：
- 辅助功能（Accessibility）：读取窗口 / 网页标题。菜单里「授权辅助功能…」会显示当前是否已授权（勾选状态实时反映系统设置），点击直接打开对应设置面板。不给权限则只显示 App 名。
- 完全磁盘访问（仅 notifier）：读取系统通知数据库。

Reads only the frontmost app and screen geometry. No network access, no user files, no implicit automation.

---

## 常见问题 / Troubleshooting

- **胶囊不出现**：确认 `/Applications/MyIsland.app` 存在且 `launchctl list | grep myisland` 有 `com.myisland.app`；重跑 `./scripts/install.sh`。
- **菜单栏点不动**：说明仍有 SketchyBar 覆盖层在运行，`./scripts/install.sh` 会自动停掉它，或手动 `pkill -x sketchybar`。
- **日志**：`/tmp/myisland-app.log`（含每次布局的屏幕、菜单栏高度、胶囊坐标，以及登录项状态：0 未注册 / 1 已启用 / 2 需批准 / 3 不存在）。

---

## License

GPL-3.0-only (see `LICENSE`).
