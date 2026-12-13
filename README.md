<div align="center">

# NotiHeader

**轻量级 macOS 刘海（Notch）AI 助手提醒与本地 Token 统计仪表盘**

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple)](https://www.apple.com/macos/)
[![Swift 6.0+](https://img.shields.io/badge/Swift-6.0%2B-F05138?logo=swift&logoColor=white)](https://swift.org/)
[![Zero Dependencies](https://img.shields.io/badge/dependencies-0-brightgreen)](#项目架构)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

[简体中文](README.md) · [English](README.en.md)

</div>

---

## 🎬 功能演示

<!-- 建议录制 15–30 秒短片（展示：AI 任务完成刘海弹出提醒 -> 点击跳回会话 -> 悬停刘海查看历史 -> 打开暗色 Bento 统计仪表盘），直接拖进 GitHub Issue/README 编辑框生成 mp4 链接，或放入 assets/demo.gif 替换下方占位符 -->

> 📹 **宣传演示视频 / GIF 占位位**
>
> 将录制的演示视频拖入 GitHub README 编辑器（GitHub 会自动托管并内联播放 `.mp4`），或放入 `assets/demo.gif` 后取消下方注释：
>
> <!-- ![NotiHeader Demo](assets/demo.gif) -->

---

## ✨ 为什么做 NotiHeader？

同时开着多个 AI 编程助手（Antigravity、Codex、Claude Code、WorkBuddy / CodeBuddy、千问、豆包等）写代码时，常见两个痛点：
1. **不知道哪个任务跑完了**——切去干别的事，忘了回来看结果，或者要挨个窗口找是哪个标签页完成了。
2. **不知道每天花了多少 Token**——各家工具日志分散在各自目录，缺少一个跨工具、跨模型、跨项目的本地统计面板。

**NotiHeader** 专注解决这两件事：**简单、克制、零第三方依赖**（纯 Apple 系统框架 + SQLite3），不做审批拦截、聊天记录渲染或宠物动画。

---

## 📊 核心功能一：本地 Token 消耗统计

- **全自动本地采集**：后台定时增量读取各 AI 工具本地日志并持久化至 SQLite，支持 `.jsonl` 与 Codex `.jsonl.zst` 压缩历史归档，自动去重与差值计算。
- **暗色 Bento 一体化仪表盘**：Token 统计与设置整合在同一窗口（左侧侧边栏一键切换），关闭窗口自动隐藏程序坞（Dock）图标，顶部菜单栏与刘海保持常驻。
- **多维度趋势与明细**：
  - 按 **日（小时级）/ 周 / 月 / 全部** 切换时间范围；
  - 按 **工具 / 模型 / 项目** 维度查看 Swift Charts 趋势图、输入/输出/缓存命中率与占比明细；
  - 菜单栏实时显示今日 Token 总消耗，每日 0 点自动刷新并写入日汇总表。
- **可选远端同步**：默认 100% 本地运行；仅在主动配置远端 HTTPS 地址后按小时分桶同步汇总数据（默认隐藏本机绝对路径）。

---

## 🔔 核心功能二：刘海与多屏实时提醒

- **四态状态感知**：区分 **工作中（迷你加载圈 + 轻提示音）/ 已完成（合成钟声强提醒）/ 需操作 / 出错**，支持自动排队（`+N`）与悬停暂停收起。
- **悬停历史托盘**：鼠标移至屏幕顶部居中，自动展开「进行中」与「最近提醒」列表，随时回看和跳转。
- **多显示器原生支持**：MacBook 刘海屏贴合硬件刘海，**外接扩展显示器**顶部居中同样支持悬停展开、实时胶囊提醒与直接点击操作。
- **宿主图标识别与点击精准定位**：
  - 在 **Orca、iTerm2、Terminal、Warp、Cursor** 等宿主中运行 Agent 时，提醒左侧自动展示实际使用的宿主软件图标；
  - 点击提醒直接跳回来源：**iTerm2 / Terminal.app** 精准切到对应标签页；**WorkBuddy / Codex** 支持 Deep Link 直达会话；**Antigravity / 千问 / 豆包工作** 支持侧边栏会话定位；其余桌面端与终端一键激活窗口。

---

## 🤖 支持的 AI Agent

| AI 工具 | 提醒接入方式 | 本地 Token 采集 | 说明 |
| --- | :---: | :---: | --- |
| **Antigravity**（桌面端 / CLI / IDE / Orca） | 自动 Hook ✅ | ✅ | 监听 `PreInvocation` / `Stop`（过滤子 Agent 与未空闲状态），支持 `~/.gemini/antigravity*` 与 Orca `agy-sessions` |
| **Codex**（CLI / 桌面端） | 自动 Hook + 日志监听 ✅ | ✅ | 监听 `UserPromptSubmit` / `Stop` / `PermissionRequest` 及 `rollout-*.jsonl`，支持 `.jsonl.zst` 历史压缩日志 |
| **Claude Code** | 自动 Hook ✅ | ✅ | 监听 `UserPromptSubmit` / `Stop` / `Notification`，按 `message.id:requestId` 去重 |
| **WorkBuddy**（桌面端） | 自动 Hook ✅ | ✅ | 监听 `~/.workbuddy/settings.json`，支持 `workbuddy://chat/{sessionId}` 直达会话 |
| **CodeBuddy CLI**（WorkBuddy CLI） | 自动 Hook ✅ | ✅ | 监听 `~/.codebuddy/settings.json`，采集 `~/.codebuddy/projects/**/*.jsonl`，点击跳回原终端/宿主 |
| **豆包工作 (DoubaoWork)** | 日志监听 ✅ | — | 轻量监听 `trajectory.jsonl`，支持侧边栏会话定位（本地无明文 token 字段，不混入估算） |
| **千问 (Qianwen.app)** | 日志监听 ✅ | 预配 (`usage.jsonl`) | 监听 `thread-events.jsonl` 的开始/完成/取消事件，点击定位对应会话 |
| **Muse** | 日志监听 ✅ | — | 监听 `*-transcript.json` 快照状态，点击激活 `Muse.app`（本地无 token 计数） |
| **Grok / Gemini CLI / 任意 CLI** | `nh run` / JSON 插件 | `nh usage` / JSON 插件 | 三档扩展：零代码包装、仅 JSON 配置或 Swift 插件（见 [docs/ADDING_AGENT.md](docs/ADDING_AGENT.md)） |

> **安全共存**：Hook 安装器写前自动生成 `.bak-notiheader` 备份，仅按精确标记增删 NotiHeader 条目，不会破坏其他工具的已有配置。

---

## 🚀 快速开始

### 环境要求

- **macOS 14.0+**（源码原生支持 Apple Silicon 与 Intel Mac）
- **Swift 6.0+**（仅需安装系统 Command Line Tools，无需完整 Xcode）

### 构建与运行

```bash
git clone <your-repo-url> notiheader
cd notiheader

# 1. 运行单元测试
swift test --enable-swift-testing

# 2. 构建并打包 dist/NotiHeader.app（含 nh 命令行助手）
./scripts/build-app.sh

# 3. 启动应用（首次启动会自动检测已安装的 AI 工具并接入 Hook）
open dist/NotiHeader.app
```

可选：将 `nh` 软链到 `PATH` 方便终端直接使用：

```bash
ln -sf "$HOME/Library/Application Support/NotiHeader/bin/nh" /usr/local/bin/nh
```

### 常用 `nh` CLI 命令

```bash
nh run -- doubao "总结今天的提交"                 # 包装任意 CLI，运行中加载、结束即提醒
nh notify --agent antigravity -m "构建完成"        # 手动发一条刘海提醒
nh stats --period day --by model                   # 终端查看今日按模型统计
nh stats --period week --by agent --json           # JSON 输出便于脚本二次处理
nh collect && nh report                            # 采集本地日志 / 触发远端上报
nh install && nh health                            # 管理 Hooks / 检查 App 状态
```

---

## 🏗️ 项目架构

```text
Sources/
├── NotiCore/       # 核心库（零 UI 依赖）：AgentSpec 插件注册表、SQLite TokenStore、增量采集器、
│                   # LogWatcher、HookInstaller、EventProcessor、LocalIPC 鉴权、UsageReporter、UpdateChecker
├── NotiHeader/     # macOS 应用：多屏刘海浮层 UI、暗色 Bento 一体化仪表盘与设置面板、
│                   # 合成提示音、本地 HTTP 服务、FocusJumper & AXSidebarNavigator
└── nh/             # 极速 CLI 助手：hook / run / notify / usage / collect / stats / install / report
```

---

## 🔒 权限、安全与隐私

- **零必需权限**：核心提醒与 Token 统计无需任何系统权限；仅按需可选开启「自动化」（iTerm2/Terminal 切标签页）与「辅助功能」（桌面端侧边栏切会话）。
- **本地 IPC 鉴权**：本地服务仅绑定 `127.0.0.1`，每次安装生成 256-bit 随机令牌（`0600` 权限），校验 `X-NotiHeader-Token` 与 `Host`，拒绝浏览器跨域请求。
- **隐私边界**：上报 Bearer Token 独立存放在 `0600` 文件（`.report-token`），非本机上报强制 HTTPS，默认仅上报项目目录名，绝不上传任何对话正文或代码内容。详见 [SECURITY.md](SECURITY.md)。

---

## 🤝 如何参与贡献与提交 PR

欢迎任何形式的贡献——无论是新增一个 AI 工具的 JSON 插件、修复 Bug、优化 UI，还是完善文档！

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
   - 如涉及核心解析/采集/安全逻辑，请在 `Tests/NotiCoreTests/NotiCoreTests.swift` 中补充单元测试；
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
