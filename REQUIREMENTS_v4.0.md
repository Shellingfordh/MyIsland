# REQUIREMENTS v4.0 — 原生灵动岛

## 目标
用一个原生 macOS 程序取代 SketchyBar 覆盖层，提供「菜单栏底边正中的玻璃胶囊 + 系统菜单栏真实图标」，并保证系统菜单栏可正常点击。

## 硬性约束
1. 胶囊窗口只能是胶囊自身大小，禁止全宽置顶 bar（会吞掉菜单栏点击）。
2. 胶囊垂直中线 = 系统菜单栏底边，按屏幕实测菜单栏高度计算，禁止写死机型或分辨率。
3. 图标与文字必须作为一个排版单元整体居中（NSTextAttachment + AutoLayout），禁止分别用像素偏移对齐。
4. 菜单栏图标必须是真正的 `NSStatusItem`，使用正式 logo，且裁掉白边。
5. 发布物必须是 universal（arm64 + x86_64）。
6. App 安装到 `/Applications/MyIsland.app`；开机自启用 `SMAppService` 注册，菜单勾选状态必须与系统设置一致，禁止只读 launchctl 状态。

## 当前功能
- 显示当前前台 App 的图标与名称，随 `NSWorkspaceDidActivateApplicationNotification` 更新。
- `NSVisualEffectView` 玻璃材质 + 品牌渐变 1px 描边。
- 菜单栏图标与胶囊右键均提供「退出 MyIsland」，以及带勾选状态的「开机启动」（中英文随系统语言），状态取自 SMAppService。
- 新通知在胶囊上展示 6 秒后自动还原；notifier 通过 kqueue 监听通知库文件变化触发，不做周期轮询。
- 正在播放信息（MediaRemote 事件）与当前窗口/网页标题（AXObserver 事件）可上屏，两者均为事件驱动；无辅助功能权限时优雅降级为 App 名。
- 正在播放必须有独立外观（封面 + 播放控制），与普通文字内容视觉区分；播放/暂停/上一首/下一首走 MRMediaRemoteSendCommand。
- 居中必须由实测内容尺寸推导，禁止常量偏移；布局日志需包含 centreX 与 screenMid 供校验。

## 明确不做
- 不再加载 `sketchybarrc` 与 `plugins/` 下的旧实现（保留作迁移参考）。
- 不引入自动登录、验证码自动化、cookie 注入等行为。

## 待迁移（旧版能力，接原生实现后再开放）
- 音量/亮度 OSD、滚轮手势。
- Context Cards、Hotness、Drop Box。

## 验收
1. `./scripts/install.sh` 一次装完，`./scripts/doctor.sh` 全绿。
2. 胶囊中线与菜单栏底边重合，日志中 `centreY == menuBarBottom`。
3. 系统菜单栏各图标与菜单均可正常点击。
4. `lipo -info` 显示 arm64 + x86_64。
5. 退出后重启电脑不会自动拉起。
