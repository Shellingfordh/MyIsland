# MyIsland — macOS 菜单栏灵动岛 / Dynamic Island for SketchyBar

<p align="center">
  <img src="assets/myisland-icon.svg" width="96" alt="MyIsland icon" />
</p>

**中文 | English**
- 本 README 已中英文合并，方便搜索与分享。

一句话：这是一个 **macOS 菜单栏灵动岛（Dynamic Island）** 风格的 **SketchyBar 插件**，让你的菜单栏像原生 **Siri 药丸**一样优雅，并提供 **OSD 替代**、**刘海适配**、**效率托盘**等能力。适合喜欢 **苹果 HIG**、极简 UI、玻璃拟态、菜单栏美化与 Apple Silicon 工作流的用户。

A single‑file **bilingual README** for better SEO and sharing. MyIsland is a **Dynamic Island‑style menu bar widget** for macOS, built on **SketchyBar**. It feels like a native **Siri pill** with **OSD replacement**, notch‑aware layout, and a lightweight **productivity tray**.

<p align="center">
  <img src="assets/hero.svg" alt="MyIsland hero" />
</p>

---

## 关键词 / Keywords（自然融入）
macOS 灵动岛、Dynamic Island for macOS、SketchyBar 菜单栏插件、菜单栏美化、原生 UI、Apple HIG、OSD 替代、Siri 药丸、刘海 MacBook、生产力工具、玻璃拟态、菜单栏小组件、Apple Silicon workflow、menu bar widget.

---

## 亮点 / Highlights
- **刘海自适配**：notch / 非 notch 自动居中对齐。
- **Notch‑aware layout**: perfectly centered on notch and non‑notch Macs.
- **OSD 替代**：音量/亮度变化由药丸原生展示。
- **OSD replacement**: native‑feeling volume/brightness feedback.
- **控制菜单**：Flux、托盘、快速切换、玻璃层、Drop Box、Context Cards、Hotness。
- **Control menu**: Flux, Tray, Quick Switch, Glass, Drop Box, Context Cards, Hotness.
- **Drop Box 投递箱**：拖拽文件 → Downloads / Desktop / Clipboard / AirDrop。
- **Drop Box workflow**: drag files → Downloads / Desktop / Clipboard / AirDrop.
- **系统语言适配**：自动本地化，可手动覆盖。
- **System‑language aware**: auto‑localized with optional override.
- **安全与可控**：不自动登录、不自动验证码、不注入 cookies。
- **Manual and safe**: no auto‑login, no captcha automation, no cookie injection.

---

## 截图 / Screenshots
> 当前为占位图，保证 README 即开即看。你可以用真实截图替换 `assets/` 中同名文件即可。

**1）菜单栏灵动岛效果** / Pill in the menu bar

![MyIsland Screenshot 1](assets/screenshot-1.svg)

**2）控制菜单** / Control menu (Flux / Tray / Quick Switch / Drop Box)

![MyIsland Screenshot 2](assets/screenshot-2.svg)

**3）Drop Box 投递箱** / Drag‑and‑drop workflow

![MyIsland Screenshot 3](assets/screenshot-3.svg)

---

## 快速开始 / Quick Start
1. 安装 SketchyBar：
   ```bash
   brew tap FelixKratz/formulae
   brew install sketchybar
   ```
1. Install SketchyBar (same commands as above).
2. 运行安装脚本（复制配置到 `~/.config/sketchybar/`、备份旧配置、安装通知监听 LaunchAgent）：
   ```bash
   ./scripts/install.sh
   ```
2. Run the installer (copies config to `~/.config/sketchybar/`, backs up the old one, installs the notifier LaunchAgent; same command as above).
3. 启动 SketchyBar：
   ```bash
   brew services start sketchybar
   ```
3. Start SketchyBar (same command as above).
4. 自检：
   ```bash
   ./scripts/doctor.sh
   ```
4. Verify the setup (same command as above).

卸载：`./scripts/uninstall.sh`（Uninstall: same command）。

---

## 操作与交互 / Controls
- **单击**：打开控制菜单（Quick Switch / 音频 / Flux / 托盘 / Drop Box / Context Cards / Hotness）。
- **Single click**: open the control menu (Quick Switch / Audio / Flux / Tray / Drop Box / Context Cards / Hotness).
- **双击**：Launchpad。
- **Double click**: Launchpad.
- **滚轮**：音量（普通滚动），亮度（Shift + 滚动）。
- **Scroll**: volume (normal), brightness (Shift + scroll).
- **键盘音量/亮度**：药丸自动显示变化。
- **Keyboard volume/brightness**: pill shows changes automatically.
- **右键菜单**：与单击相同的控制菜单（Flux、托盘、快速切换、玻璃层、Drop Box、Context Cards、Hotness）。
- **Right click**: same control menu as single click (Flux, Tray, Quick Switch, Glass, Drop Box, Context Cards, Hotness).
- **Flux 预设**：暖/中/冷三档 + 自定义时间/色温。
- **Flux presets**: warm/neutral/cool + custom schedule/temp.
- **上下文卡片**：右键菜单可查看当前 App / 媒体 / Focus / 系统状态。
- **Context Cards**: right‑click to view app/media/focus/system.
- **热度托盘**：可选开启 Google Trends + GitHub Trending 摘要（默认关闭）。
- **Hotness Tray**: optional Google Trends + GitHub Trending summary (off by default).

---

## Drop Box（刘海效率托盘）
一个**安全的拖拽投递工作流**，不涉及危险自动化。
Safe drag‑and‑drop workflow without risky automation.

1. 右键菜单 → `Drop Box` 打开投递目录。
1. Right click → `Drop Box` to open the folder.
2. 右键菜单 → `Drop → Downloads/Desktop/Clipboard/AirDrop` 选择目标。
2. Right click → `Drop → Downloads/Desktop/Clipboard/AirDrop` to select a target.
3. 拖拽文件到投递目录，药丸会在 ~1 秒内确认动作。
3. Drag files in; the pill confirms within ~1s.

默认投递目录：`~/Downloads/MyIslandDrop`（可用 `USER_DROP_DIR` 自定义）。
Default folder: `~/Downloads/MyIslandDrop` (override with `USER_DROP_DIR`).

---

## 配置 / Configuration
- `userconfig.example.sh` → 复制为 `userconfig.sh`，用于位置偏移、玻璃层宽度等微调。
- `userconfig.example.sh` → copy to `userconfig.sh` for offsets and glass width.
- `config.example.json` → 复制为 `config.json`，用于热度/上下文开关与缓存。
- `config.example.json` → copy to `config.json` for hotness/context toggles & cache.
- `README_CONFIG.md` → 深入文档（结构与实现细节）。
- `README_CONFIG.md` → deep‑dive docs.
- `scripts/install.sh` / `scripts/uninstall.sh` / `scripts/doctor.sh` → 安装、卸载、自检。
- `scripts/install.sh` / `scripts/uninstall.sh` / `scripts/doctor.sh` → install, uninstall, self-check.

---

## 依赖 / Dependencies
必需：
- macOS + **SketchyBar**（`brew tap FelixKratz/formulae && brew install sketchybar`）
- `osascript`, `curl`, `perl`
- `python3`（热度解析、上下文卡片、通知监听、config.json）
Required:
- macOS + **SketchyBar** (same install command as above)
- `osascript`, `curl`, `perl`
- `python3` (hotness parsing, context cards, notification watcher, config.json)

可选：
- `brightness` CLI（滚轮调亮度）
- `nightlight` CLI（Flux 风格夜览控制）
Optional:
- `brightness` CLI (scroll brightness)
- `nightlight` CLI (Flux‑style Night Shift control)

---

## 隐私与安全 / Privacy & Safety
MyIsland 只响应**用户主动行为**，不做隐式自动化，不会自动登录、自动验证码或注入 cookies。
MyIsland reacts only to explicit user actions. No auto‑login, no captcha automation, no cookie injection.

---

## 常见问题 / Troubleshooting
- **通知不显示**：通知监听需要读取通知数据库，请给运行 `notifier.sh` 的进程（LaunchAgent 下的 `/bin/bash`，或终端）开启「完全磁盘访问权限」；并确认 `scripts/doctor.sh` 的通知数据库检查通过。
- **Notifications not showing**: the watcher reads the Notification Center database; grant Full Disk Access to the process running `notifier.sh` (the `/bin/bash` LaunchAgent, or your terminal), and check `scripts/doctor.sh`.
- **权限弹窗**：首次运行请允许 `System Events` 权限。
- **Permission prompts**: allow `System Events` when prompted.
- **药丸不显示**：确认 SketchyBar 已运行（`brew services start sketchybar`），并在 系统设置 → 隐私与安全性 → 辅助功能 中允许 SketchyBar。
- **Pill not showing**: make sure SketchyBar is running and allowed in System Settings → Privacy & Security → Accessibility.

---

## 文档 / Docs
- `README_CONFIG.md`
- `REQUIREMENTS_v3.0.md`

---

## License
GPL-3.0-only (see `LICENSE`).
