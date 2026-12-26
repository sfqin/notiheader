<div align="center">

# NotiHeader

**轻量级 macOS 刘海（Notch）AI 助手提醒与本地 Token 统计仪表盘**

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple)](https://www.apple.com/macos/)
[![Swift 6.0+](https://img.shields.io/badge/Swift-6.0%2B-F05138?logo=swift&logoColor=white)](https://swift.org/)
[![Zero Dependencies](https://img.shields.io/badge/dependencies-0-brightgreen)](#项目架构)
[![Release](https://img.shields.io/github/v/release/sfqin/notiheader?color=2B7FFF)](https://github.com/sfqin/notiheader/releases/latest)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

[简体中文](README.md) · [English](README.en.md)

</div>

---

## 🎬 功能演示

https://github.com/user-attachments/assets/aec6db07-5125-4f5f-b722-56511ac5a197

<p align="center">
  <a href="https://github.com/sfqin/notiheader/releases/latest">⬇ 下载最新版 NotiHeader.app</a>
</p>

---

## ✨ 为什么做 NotiHeader？

同时使用多个 AI 编程助手（Antigravity、Codex、Claude Code、OpenCode、WorkBuddy / CodeBuddy、千问、豆包等）写代码时，常见两个痛点：

1. **不知道哪个任务跑完了**——切去处理别的事务，忘了回来看结果，或者要挨个窗口找是哪个会话完成了。
2. **不知道每天消耗了多少 Token**——各家工具日志分散在不同目录，缺少一个跨工具、跨模型、跨项目的本地统计面板。

**NotiHeader** 专注解决这两件事：**轻量、克制、零第三方依赖**（纯 Apple 系统框架 + SQLite3），支持 **中文 / English** 一键切换、**开机自启动** 与 **版本检查更新**。

---

## 📊 核心功能一：本地 Token 消耗统计

- **全自动本地采集**：后台定时增量解析各 AI 工具本地日志与数据库（支持 `.jsonl`、Codex `.jsonl.zst` 归档及 OpenCode SQLite WAL），自动去重与差值计算。
- **暗色 Bento 一体化仪表盘**：Token 统计与设置整合在同一窗口（左侧侧边栏一键切换），关闭窗口自动隐藏程序坞（Dock）图标，顶部菜单栏与刘海保持常驻。
- **多维度趋势与交互明细**：
  - 按 **今天（每小时）/ 按日（每日）/ 按月（每月）/ 全部** 切换时间维度，鼠标悬停柱状图实时展示分项明细浮窗；
  - 按 **工具 / 模型 / 项目** 维度查看 Swift Charts 趋势图、输入 / 输出 / 缓存命中率与占比明细；图表图例顺序与配色按总消耗固定，与下方明细表保持一致；
  - **项目 2 级模型明细与路径提示**：在「按项目明细」中点击任意项目可展开该项目下各模型的消耗排行（从大到小）；鼠标悬停项目即显示**绝对路径**浮窗（名称过长被省略时同时展示完整项目名；长模型名悬停同样显示全称）；
  - **智能项目归属**：自动合并未知/临时目录，并将 Claude Code 子 Agent、OpenCode 子会话及 Git Worktree 归属到主项目仓库下统计；
  - 菜单栏实时显示今日 Token 总消耗，每日 0 点自动刷新并写入日汇总表。
- **纯本地优先，可选远端上报**：默认 100% 本地运行；仅在主动配置远端 HTTPS 地址后按小时分桶同步汇总数据（默认隐藏本机绝对路径）。

---

## 🔔 核心功能二：主屏刘海实时提醒

- **主屏专注呈现**：仅在主显示器顶部刘海贴合展示（不打扰扩展屏工作区），无物理刘海的屏幕自动适配顶部居中胶囊。
- **四态状态感知与可调音效**：区分 **工作中（迷你加载圈 + 轻提示音）/ 已完成（合成钟声强提醒，支持自定义时长与音量）/ 需操作 / 出错**，自动过滤鉴权刷新、空闲等待、后台预测等噪声事件。
- **悬停历史托盘**：鼠标移至主屏顶部居中，自动展开「进行中」与「最近 5 条提醒」，支持点击跳转与一键清空。
- **宿主图标 + 模型角标，一眼识别**：
  - 在 **Orca、Warp、iTerm2、Terminal、Cursor** 等宿主软件中运行 Agent 时，主图标显示实际使用的宿主软件，左下角叠加当前模型/工具品牌角标（Gemini / Claude / Codex / OpenCode / CodeBuddy 等）；
  - 点击提醒优先走来源的原生入口：**iTerm2** 可请求显示已有面板，**Codex 桌面 / WorkBuddy** 可请求显示已核对的本地会话，**Orca** 可通过自带 CLI 定位本地聊天/工作区与内置终端，缺少依据时仅打开来源。**Antigravity / 千问 / Orca（同工作区多标签）** 只使用 macOS 已授予该目标的权限，无 App 内权限开关；未授权时只打开来源或停在工作区上次标签。豆包工作当前只完成普通打开的实机验证；Apple Terminal 等其他宿主默认普通激活。参见[原生跳转与验收边界](docs/NATIVE-SESSION-JUMPS.md)。

---

## 🤖 支持的 AI Agent

| AI 工具 | 提醒接入方式 | 本地 Token 采集 | 说明 |
| --- | :---: | :---: | --- |
| **Antigravity**（桌面端 / CLI / IDE / Orca） | 自动 Hook ✅ | ✅ | 监听 `PreInvocation` / `Stop`（过滤子 Agent 与未空闲状态），支持 `~/.gemini/antigravity*` 与 Orca `agy-sessions` |
| **Codex**（CLI / 桌面端 / Orca） | 自动 Hook + 日志监听 ✅ | ✅ | 监听 `UserPromptSubmit` / `Stop` / `PermissionRequest` 及 `rollout-*.jsonl`，支持 `.jsonl.zst` 归档，过滤 Orca 后台预测。使用子智能体时只显示主会话进度和完成提醒，保留审批和错误提示 |
| **Claude Code** | 自动 Hook ✅ | ✅ | 监听 `UserPromptSubmit` / `Stop` / `Notification`，子 Agent 自动归属父会话项目目录 |
| **OpenCode**（CLI / Orca） | 自动插件 ✅ | ✅ | 自动安装 `~/.config/opencode/plugins/notiheader.js`（兼容 v1/v2 与 Orca），增量采集 `~/.local/share/opencode/opencode.db` |
| **WorkBuddy**（桌面端） | 自动 Hook ✅ | ✅ | 监听 `~/.workbuddy/settings.json`，支持 `workbuddy://chat/{sessionId}` 直达会话 |
| **CodeBuddy CLI**（WorkBuddy CLI） | 自动 Hook ✅ | ✅ | 监听 `~/.codebuddy/settings.json`，采集 `~/.codebuddy/projects/**/*.jsonl`，点击跳回原终端/宿主 |
| **豆包工作 (DoubaoWork)** | [官方 Stop 私有插件](integrations/doubao-stop/README.md) | — | 需受支持的本机稳定签名构建。已安装个人插件后自动接收验真 Stop，不从旧轨迹猜测；未发 Stop 的取消或整轮失败不提醒。点击只确认可打开来源。 |
| **千问 (Qianwen.app)** | 日志监听 ✅ | ✅ | 监听 `thread-events.jsonl` 的开始/完成/取消事件，采集 `usage.jsonl`，点击定位对应会话 |
| **Muse** | 日志监听 ✅ | — | 监听 `*-transcript.json` 快照状态，点击激活 `Muse.app`（本地无 token 计数） |
| **Grok / Gemini CLI / 任意 CLI** | `nh run` / JSON 插件 | `nh usage` / JSON 插件 | 三档扩展：零代码包装、声明式 JSON 配置或 Swift 插件（见 [docs/ADDING_AGENT.md](docs/ADDING_AGENT.md)） |

> **安全共存**：Hook 安装器写前自动生成 `.bak-notiheader` 备份，仅按精确标记增删 NotiHeader 条目，不会破坏其他工具的已有配置。

---

## 🚀 快速开始

### 环境要求

- **v0.1.18 起提供 Intel 与 Apple Silicon 通用包 `NotiHeader-v<版本>-macos-universal.zip`，最低 macOS 14.0。** 已在 GitHub 的 macOS Sequoia 15.8.3 双架构运行器通过原生启动、提醒 IPC、统计与重启测试。macOS 14 及不同型号实体机仍待运行验收。旧版 v0.1.17 仅含 arm64。
- 默认公共包采用 ad-hoc 签名。「检查更新」提供与版本匹配的通用包下载入口或 GitHub Release 页面，下载后手动替换应用。应用内自动安装及权限继承依赖独立配置的受信签名与 Sparkle 渠道。
- **Swift 6.0+**（仅需系统 Command Line Tools，无需完整 Xcode）

### 构建与运行

```bash
git clone https://github.com/sfqin/notiheader.git notiheader
cd notiheader

# 1. 运行单元测试
swift test --enable-swift-testing

# 2. 构建并打包 dist/NotiHeader.app（含 nh 命令行助手）
./scripts/build-app.sh

# 3. 启动应用（首次启动会自动检测已安装的 AI 工具并接入 Hook / 插件）
open dist/NotiHeader.app
```

可选：将 `nh` 软链到 `PATH` 方便终端直接使用：

```bash
ln -sf "$HOME/Library/Application Support/NotiHeader/bin/nh" /usr/local/bin/nh
```

### 常用 `nh` CLI 命令

```bash
nh run -- qwen "总结今天的提交"                   # 包装受支持的 CLI，运行中加载、结束即提醒
nh notify --agent antigravity -m "构建完成"        # 手动发一条刘海提醒
nh stats --period day --by model                   # 终端查看今日按模型统计
nh stats --period daily --by agent --json          # JSON 输出便于脚本二次处理
nh collect && nh report                            # 采集本地日志 / 触发远端上报
nh install && nh health                            # 管理 Hooks / 检查 App 状态
```

---

## 🏗️ 项目架构

```text
Sources/
├── NotiCore/       # 核心库（零 UI 依赖）：AgentSpec 插件注册表、SQLite TokenStore、增量采集器
│                   # （JSONL / Codex / OpenCode）、LogWatcher、HookInstaller、EventProcessor、
│                   # LocalIPC 鉴权、UsageReporter、UpdateChecker、多语言配置
├── NotiHeader/     # macOS 应用：主屏刘海浮层 UI、暗色 Bento 一体化仪表盘与设置面板（中/英双语）、
│                   # 合成提示音、本地 HTTP 服务、FocusJumper & AXSidebarNavigator
└── nh/             # 极速 CLI 助手：hook / run / notify / usage / collect / stats / install / report
```

---

## 🔒 权限、安全与隐私

- **零必需权限**：核心提醒与 Token 统计无需任何系统权限；原生会话链接与 iTerm2 面板定位无需 AppleScript 或「自动化」；三个受支持桌面应用仅使用系统已有的分应用授权，无需再配置或刷新；没有目标许可只普通激活，不申请整机权限。
- **本地 IPC 鉴权**：本地服务仅绑定 `127.0.0.1`，每次安装生成 256-bit 随机令牌（`0600` 权限），校验 `X-NotiHeader-Token` 与 `Host`，拒绝浏览器跨域请求。
- **隐私边界**：远端上报 Bearer Token 独立存放在 `0600` 文件（`.report-token`），非本机上报强制 HTTPS，默认仅上报项目目录名，绝不上传任何对话正文或代码内容。详见 [SECURITY.md](SECURITY.md)。

---

## 🤝 如何参与贡献与提交 PR

欢迎任何形式的贡献——无论是新增一个 AI 工具的 JSON 插件、修复 Bug、优化 UI，还是完善文档！

### 本地开发与线上并行调试（Dev 隔离模式）

如果你本机已经安装了线上版 `/Applications/NotiHeader.app`，日常修 Bug / 改 UI 时可以直接运行 **Dev 隔离模式**，与线上版**同时并行运行、互不干扰**：

| 项目 | 线上版（Production） | 开发版（Dev） |
| :--- | :--- | :--- |
| 应用位置 | `/Applications/NotiHeader.app` | `dist-dev/NotiHeader Dev.app`（或 `swift run NotiHeader`） |
| Bundle ID | `io.notiheader.app` | `io.notiheader.app.dev` |
| 数据目录 | `~/Library/Application Support/NotiHeader/` | `~/Library/Application Support/NotiHeader-Dev/` |
| 默认监听端口 | `47321` | `47322` |
| 全局 AI Hooks | 自动安装 / 维护 | **跳过自动安装**，不修改线上 Hook 配置与 `NotiHeader/bin/nh` |
| 视觉区分 | 白色微光边框、`✨` 菜单栏图标、绿色运行状态 | **琥珀橙边框 + `DEV` 胶囊标签**（顶部刘海提醒、刘海托盘、主窗口与 `🔨 DEV` 菜单栏均可见） |

常用调试命令：

```bash
# 1. 快速编译并启动 Dev 版（不影响正在运行的线上 /Applications/NotiHeader.app）
./scripts/dev-app.sh

# 2. 需要用真实 Token 数据调试仪表盘时，先热备份一份线上 SQLite 到 Dev 目录再启动
./scripts/dev-app.sh --sync-db

# 3. 仅向 Dev 实例发送测试提醒（顶部会弹出带琥珀橙边框和 DEV 标签的刘海卡片）
NOTIHEADER_DEV=1 "dist-dev/NotiHeader Dev.app/Contents/MacOS/nh" notify --kind completed --message "Dev 测试提醒"

# 4. 仅停止 Dev 实例（线上版保持运行）
./scripts/dev-app.sh --stop
```

> 提示：
> - 当线上版和 Dev 版同时运行时，Dev 版保持与线上版相同的**顶部居中刘海位置**，但整体收窄为 `330pt`（线上版 `430pt`）并带琥珀橙边框、`DEV` 标签和一键关闭按钮，同时在空闲时让出顶部悬停热区给线上版；需要查看 Dev 历史托盘或发测试提醒时，可直接点菜单栏 `🔨 DEV` 里的「展开 / 收起 Dev 刘海托盘」或「发送 Dev 测试提醒」。
> - 也可通过环境变量 `NOTIHEADER_DEV=1` 或 `NOTIHEADER_DATA_DIR=/自定义路径` 强制将任意构建或 `nh` 命令路由到隔离环境。

### 提交 PR 流程

1. **Fork 本仓库**并克隆到本地：
   ```bash
   git clone https://github.com/<你的用户名>/notiheader.git
   cd notiheader
   ```
2. **创建功能分支**：
   ```bash
   git checkout -b feat/add-my-agent
   ```
3. **开发并验证**：
   - 保持**零第三方依赖**原则（仅使用 Apple 系统框架与 SQLite3）；
   - 如涉及核心解析 / 采集 / 安全逻辑，请在 `Tests/NotiCoreTests/NotiCoreTests.swift` 中补充单元测试；
   - 提交前确保本地测试与打包全部通过：
     ```bash
     swift test --enable-swift-testing
     ./scripts/build-app.sh
     ```
4. **提交并推送分支**：
   ```bash
   git add .
   git commit -m "feat: add support for <your-agent>"
   git push origin feat/add-my-agent
   ```
5. **发起 Pull Request**：在 GitHub 上提交 PR，简述改动背景、测试结果；如果涉及 UI 改动，建议附上截图或录屏。

> 想接入一款新的 AI 工具？绝大多数场景只需新增一份声明式 JSON，无需改 Swift 代码，详情请看 [docs/ADDING_AGENT.md](docs/ADDING_AGENT.md) 与 [CONTRIBUTING.md](CONTRIBUTING.md)。

---

## 📚 相关文档

- [方案设计](docs/DESIGN.md) · [扩展新 AI 工具](docs/ADDING_AGENT.md) · [安全说明](SECURITY.md) · [贡献指南](CONTRIBUTING.md) · [更新日志](CHANGELOG.md)

## 致谢

架构与设计思路参考了以下优秀开源项目：`vibe-notch`、`notchi`、`notch-so-good`、`ccusage`、`DynamicNotchKit`、`NotchDrop`、`boring.notch`。

## License

[MIT](LICENSE)

授权与版本更新：见[本机授权与可信更新](docs/MACOS-PERMISSIONS-AND-UPDATES.md)。临时本机版仅检查更新，不自动下载安装。
