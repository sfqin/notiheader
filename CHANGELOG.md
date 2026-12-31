# Changelog

All notable changes to NotiHeader will be documented in this file.

## v0.1.28 (build 44)

### 中文说明
- 在「按工具明细」中点击工具行，即可展开当前时间范围内各模型的 Token 用量。模型按总量从高到低排列，显示输入、输出、缓存读取、调用次数以及工具内占比。再次点击可收起明细。

### English
- Click a row in the Agent breakdown to see per-model Token usage for the selected time range. Models are sorted by total usage and show input, output, cache reads, call counts, and their share of the agent's total. Click the row again to collapse the details.

## v0.1.27 (build 41)

### 中文说明
- 修复其他应用处于 macOS 原生全屏时，从顶部菜单栏打开 Token 统计面板无法显示的问题。现在面板会直接显示在当前全屏应用上方，无需切回普通桌面；召回已有或最小化面板同样生效，同时保留面板自身的全屏按钮功能。

### English
- Fixed the Token statistics dashboard failing to appear when opened from the menu bar while another app is in macOS native full screen. The dashboard now presents directly above the active full-screen Space without switching back to the desktop, including when restoring an existing or minimized window, while keeping its own full-screen button working.

## v0.1.26 (build 40)

### 中文说明
- 修复 Codex 启动子智能体时重复显示「进行中」和再次提醒上一轮回复的问题。每个主会话只显示一条进度，完成时提醒一次。审批请求和错误仍会提示。

### English
- Fixed duplicate progress entries and repeated alerts for earlier replies when Codex starts subagents. Each main thread shows one progress entry and sends one completion alert. Approval requests and errors still appear.

## v0.1.25 (build 39)

### 中文说明
- 新增 **按项目明细悬停绝对路径提示**：在「按项目明细」中，鼠标移至任意项目名称区域即可立即弹出置顶浮窗显示该项目**绝对路径**（名称未截断时单行展示路径，截断时双行展示「完整项目名 + 绝对路径」）。
- 优化浮窗定位逻辑：基于行顶部动态对齐（`6pt` 间距）并支持超长路径自动换行，避免遮挡文字或溢出。
- 更新中英文 README，补充图表固定图例配色、项目 2 级模型明细与悬停绝对路径提示说明。
- 优化 GitHub Release 发布流水线：自动提取 `CHANGELOG.md` 对应版本的中英文双语说明作为 Release 正文。

### English
- **Project absolute-path hover tooltip**: In the Project Breakdown table, hovering over any project name immediately shows a top-layered tooltip with the project's **absolute path** (single-line path when untruncated, or full project name + absolute path when truncated).
- **Improved tooltip placement**: Dynamically anchored `6pt` above the row with wrapping support for long paths so bubbles never overlap row text or clip awkwardly.
- **Updated bilingual README**: Documented deterministic chart legend order/colors, click-to-expand 2-level project → model breakdown, and project absolute-path hover tooltips in both `README.md` and `README.en.md`.
- **Automated bilingual GitHub Release notes**: Updated `.github/workflows/release.yml` to extract the matching version section from `CHANGELOG.md` as the Release body.

## v0.1.24 (build 38)

- 优化 **按项目明细表格布局与悬停全称展示**：收紧右侧数字列宽为项目名与模型名腾出充足展示空间，减少常规名称被省略截断；当名称过长发生截断时，鼠标悬停立即弹出置顶全称浮窗（项目同时展示完整路径）。
- 新增 **本地开发隔离模式（Dev Mode）**：提供 `./scripts/dev-app.sh` 一键启动脚本，支持与线上 `/Applications/NotiHeader.app` 并行运行（独立 Bundle ID `io.notiheader.app.dev`、独立数据目录 `NotiHeader-Dev`、独立端口 `47322`，且跳过自动改写全局 Hooks）；顶部刘海提醒、窄版历史托盘（`330pt`）、菜单栏与主窗口统一使用琥珀橙边框和 `DEV` 胶囊标识区分。
- 在中英文 README 中补充 Dev 隔离调试模式与并行使用指南。

## v0.1.23 (build 37)

- 修复仪表盘柱状图刷新时图例顺序和配色随机变动的问题：按总消耗从高到低固定 Top 6 系列与配色（`其他` 固定置末），并与下方明细表配色保持一致。
- 新增 **按项目明细 2 级模型列表**：在「按项目」视图中点击任意项目行，平滑展开该项目下各模型的消耗明细（输入、输出、缓存读、调用、总计及项目内占比），按总消耗从大到小排列。
- 修复在 Orca 等宿主软件中运行 Claude Code（`claude.app` 后台封装包）触发二次提问或提醒时，宿主图标误显示为系统默认空白图标的问题，改为跳过 `LSBackgroundOnly` 包装进程，正确识别真实宿主应用图标与跳转目标。

## v0.1.22 (build 36)

- 新增 **Orca 聊天精准跳转**：点击 Orca 内触发的提醒时，通过 Orca 自带 CLI 按本地会话 ID 定位；机器人聊天直接打开，仓库工作区自动切换到目标工作区。
- 新增 **Orca 多标签页精准定位**：同一工作区打开多个聊天标签时，授予 Orca 分应用辅助功能许可后自动按标题点中对应标签（跨语言匹配且严格避免重名误点）；未授权或标签不唯一时保守停在工作区当前标签。
- 新增 **Orca 终端定位**：在 Orca 内置终端中通过 `nh notify` 触发的本地提醒，点击时可直接切换至原终端。
- 更新设置页中英文精准跳转权限指引，加入 Orca 配置说明。

## v0.1.18 (build 32)

- Compile and merge both native slices of the app and bundled `nh` before signing. Require macOS 14.0, check all nested native components, and verify the archived bundle.
- Publish one canonical Universal ZIP after native CI checks on both runner architectures. The public updater selects only that version-matched ZIP or falls back to the verified release page for manual installation.
- Run the same release archive natively on Intel and Apple silicon GitHub macOS runners, including app startup, authenticated local IPC, usage persistence and restart.

## v0.1.17

- 精简「提醒与音效」及「Hook 与扩展」，加入中英文三步精准跳转权限指引。
- 过滤 Codex 内部评估 JSON；正常提醒和审批提示保留。
- Codex、WorkBuddy、iTerm2 优先原生会话入口，不能可靠定位则普通打开；支持的 macOS 上自动识别已有的指定应用权限。
- 新增独立豆包官方 Stop 模板及可选受信更新工具。公开默认包不启用依赖专用本机签名的 Stop 桥接或自动安装渠道。
- 公开预编译为 Apple Silicon arm64，最低 macOS 14.0；Intel 仅交叉编译，未做实机验收。

## [0.1.2] - 2026-12-13

### Improvements
- Added web-redirect fallback (`https://github.com/<repo>/releases/latest`) in `UpdateChecker` when unauthenticated GitHub API requests hit 403/429 rate limits (e.g. on shared VPN exit IPs).
- Added 1-hour periodic background update check when Auto-Check Updates is enabled, deduplicating notch notifications per release version.

## [0.1.1] - 2026-12-13

### Security & Reliability
- Hardened `~/Library/Application Support/NotiHeader` directory permissions (`0700`) and added `lstat` ownership/mode/symlink validation to `LocalIPC.readToken`.
- Restricted `EventProcessor` transcript reading to allowed AI agent log roots with `O_NOFOLLOW` symlink rejection and fixed the 256 KB tail boundary edge case.
- Added symlink cycle detection (`lstat` inode tracking), max depth, and result caps to `FileGlob`.
- Preserved original file permissions (`0600`) and symlink targets in `HookInstaller`, and rejected malformed `hooks` schemas instead of silently overwriting.
- Added atomic `TokenStore.upsertVerified` so failed SQLite writes never advance collector file offsets; gated one-time DB normalizations via `kv` migration version.
- Fixed `LogWatcher` non-reentrant `poll()`, 4 MB per-tick read cap, file truncation reset, and multi-event preservation within a single poll window.
- Fixed Codex counter-reset detection across all fields and prevented `.jsonl` / `.jsonl.zst` archive collisions; replaced `Date()` timestamp fallback with file `mtime`.
- Fixed timeout data races in `nh`, `SIGINT`/`SIGTERM` inheritance in `nh run`, added `0.5s` AX IPC timeout in `AXSidebarNavigator`, and removed ~550 lines of dead legacy UI views.

## [0.1.0] - 2026-12-11

### Added
- Notch overlay alerts with working / completed / attention / error states, hover history tray, and synthesized completion chimes.
- Click-to-focus jumping for iTerm2, Terminal.app, Orca, Antigravity, Codex, WorkBuddy, Qianwen, DoubaoWork, Muse, and standard desktop apps/terminals.
- Local SQLite token usage tracking with daily/weekly/monthly Swift Charts stats window and `nh` CLI (`hook`, `run`, `notify`, `usage`, `collect`, `stats`, `install`, `uninstall`, `report`, `health`).
- Declarative JSON plugin system (`~/Library/Application Support/NotiHeader/agents/*.json`) and non-destructive Hook Installer.
- Optional hourly HTTP reporting with `0600`-isolated Bearer tokens, HTTPS enforcement, and project basename anonymization.
- Per-install loopback IPC authentication (`X-NotiHeader-Token`) with browser `Origin` and `Host` validation.
