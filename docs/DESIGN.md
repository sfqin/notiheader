# NotiHeader 方案设计

> 一个 macOS 刘海（Notch）小工具：**AI 编程助手任务完成时在刘海弹出一行提醒 + 提示音，点击跳回对应窗口**；顺带在本地统计各 AI 工具的 token 消耗。
>
> 定位：**轻量、只做提醒和统计**。不做刘海里审批权限、聊天记录、宠物动画等复杂功能。

- 状态：v0.1 已实现（更新记录见 [CHANGELOG.md](../CHANGELOG.md)）
- 技术栈：Swift 5.10+ / SwiftUI / AppKit，SwiftPM 构建（不依赖 Xcode 工程），零第三方依赖
- 系统要求：macOS 14+（有无刘海都能用，无刘海时显示在屏幕顶部中央）
- 许可证：MIT

---

## 1. 参考的开源项目

| 项目 | 做法 | 我们借鉴 / 不借鉴的地方 |
| --- | --- | --- |
| [farouqaldori/vibe-notch](https://github.com/farouqaldori/vibe-notch)（Apache-2.0） | Claude Code 刘海浮层，首次启动自动安装 hooks，刘海里可审批工具调用、看聊天记录 | ✅ 首次启动自动装 hooks；✅ 刘海浮层窗口的做法<br>❌ 审批、聊天记录（太重） |
| [sk-ruban/notchi](https://github.com/sk-ruban/notchi) | 支持 Claude Code + Codex，显示 thinking/working/权限等状态，带提示音和每日用量 | ✅ 一个 App 支持多种 agent；✅ 提示音；✅ 每日用量<br>❌ 情绪识别、需要调用 API |
| [deepshal99/notch-so-good](https://github.com/deepshal99/notch-so-good)（MIT） | 刘海黑色胶囊，按颜色区分：绿=完成、蓝=提问、黄=权限 | ✅ 用颜色区分事件类型 |
| [ryoppippi/ccusage](https://github.com/ryoppippi/ccusage)（MIT） | 读本地 JSONL 日志统计 Claude Code / Codex 等的 token，按日/周/月汇总 | ✅ **只读本地日志、不上传**；✅ 按 `message.id + requestId` 去重；✅ 输入、输出、缓存读、缓存写分开统计 |
| [MrKai77/DynamicNotchKit](https://github.com/MrKai77/DynamicNotchKit)、[Lakr233/NotchDrop](https://github.com/Lakr233/NotchDrop)、[TheBoredTeam/boring.notch](https://github.com/TheBoredTeam/boring.notch) | 刘海窗口的尺寸计算（`safeAreaInsets`、`auxiliaryTopLeftArea`）、无刘海时的兜底 | ✅ 参考刘海尺寸计算方法；为保持零依赖，自己写一个约 150 行的浮层窗口 |

**结论**：大家基本都是 **"agent 的 hook → 本地进程通信 → 刘海浮层"** 这一套。我们照这个思路做，但比它们更简单，同时多做两件事：**用插件描述支持更多工具**、**点击提醒定位到终端标签页**。

---

## 2. 功能范围

### 2.1 第一版要做的

**刘海提醒**
1. 会话**开始工作**时播放一声轻柔的 `ding`（默认 `Tink` 28% 音量），刘海保持收起不遮挡屏幕；把鼠标移到刘海上即可在顶部「进行中」看到带小 loading 旋转角标的活跃会话（支持点击跳转）。任务**完成 / 需操作**时自动展开刘海、切换为绿/黄点状态并播放更醒目的强提醒音效（默认 `Hero` 100% 音量），几秒后自动收起。
2. 同时支持桌面端（Codex 桌面端、Antigravity、Claude 桌面端、WorkBuddy、豆包工作、千问等）和命令行（Claude Code、Codex CLI 等）。
3. **点击提醒跳回原处**：iTerm2 / Terminal.app 定位到具体标签页，桌面端通过 Deep Link 或辅助功能侧边栏导航直达具体会话，其余应用激活对应窗口。
4. **可扩展**：新增一个工具通常只需加一个 JSON 描述文件；没有 hook 的命令行工具用 `nh run -- <命令>` 包一下即可。

**token 统计**
1. 本地 SQLite 长期保存。
2. 按 **工具 / 模型 / 项目** 统计。
3. 按 **日（精确到小时）/ 周 / 月** 查看。
4. 每天 0 点刷新"今日"数据，并把前一天的数据写入日汇总表。
5. 后台定时采集（默认 2 分钟一次）；可选定时上报到你配置的 HTTP 地址（不配置就不上报）。

### 2.2 明确不做的（保持简单）

- 刘海里审批 / 拒绝工具调用、回复 agent
- 聊天记录渲染、会话列表
- 宠物 / 动画形象、情绪识别
- 费用（美元）估算（以后可能加，见路线图）
- 云端账号体系

---

## 3. 整体架构

```mermaid
flowchart LR
    subgraph Agents["AI 工具"]
        CC["Claude Code"]
        CX["Codex CLI / 桌面端"]
        AG["Antigravity"]
        OT["豆包 / 千问 / Grok ...<br/>(nh run 包装)"]
    end

    subgraph Helper["nh 命令行助手"]
        H["nh hook / nh run / nh notify<br/>记录进程链、tty、终端类型"]
    end

    subgraph App["NotiHeader.app (菜单栏常驻)"]
        S["本地 HTTP 服务<br/>127.0.0.1:47321"]
        P["事件处理<br/>(按插件描述生成摘要/过滤)"]
        N["刘海浮层 + 提示音"]
        F["点击定位<br/>(AppleScript / 激活应用)"]
        C["token 采集器<br/>(定时增量读日志)"]
        DB[("SQLite<br/>usage.sqlite")]
        UI["菜单栏 + 统计窗口"]
        R["可选: HTTP 上报"]
    end

    CC -- "hook 输入 (stdin)" --> H
    CX -- "hook 输入 (stdin)" --> H
    AG -- "hook 输入 (stdin)" --> H
    OT --> H
    H -- "POST /v1/event" --> S --> P --> N --> F
    Logs["各工具本地日志<br/>~/.claude ~/.codex ~/.gemini"] --> C --> DB --> UI
    DB --> R
```

### 3.1 代码结构（SwiftPM）

```
notiheader/
├── Package.swift
├── Sources/
│   ├── NotiCore/          # 共享库（App 和 nh 都用）
│   │   ├── Models.swift          # 事件结构、启动上下文、用量记录
│   │   ├── JSONValue.swift       # 动态 JSON + 路径取值 (a.b[0].c / a[*].text)
│   │   ├── AgentSpec.swift       # 插件描述 + 注册表
│   │   ├── BuiltinAgents.swift   # 内置插件（就是 JSON，可当示例）
│   │   ├── ProcessTree.swift     # 进程链 / tty 采集
│   │   ├── TokenStore.swift      # SQLite 存储与汇总查询
│   │   ├── Collectors.swift      # token 采集器（通用 JSONL + Codex）
│   │   ├── FileGlob.swift        # glob、只读 SQLite 工具
│   │   ├── HookInstaller.swift   # 各工具 hooks 的安装 / 卸载
│   │   ├── EventProcessor.swift  # 事件过滤、transcript 摘要提取
│   │   ├── Reporter.swift        # 可选远端 HTTP 定时上报
│   │   ├── Formatters.swift      # 日/周/月范围与 Token 格式化
│   │   └── Config.swift          # 用户配置
│   ├── NotiHeader/        # macOS App（菜单栏 + 刘海 + 统计窗口 + 设置）
│   └── nh/                # 命令行助手
├── Tests/NotiCoreTests/   # Swift Testing 单元测试
├── scripts/build-app.sh   # 打包 .app（ad-hoc 签名）
└── docs/                  # DESIGN.md / ADDING_AGENT.md
```

---

## 4. 刘海提醒

### 4.1 事件从哪来

| 工具 | 接入方式 | 触发「工作中」/「完成」的事件 | 摘要来源 |
| --- | --- | --- | --- |
| Claude Code | `~/.claude/settings.json` 的 `hooks` | `UserPromptSubmit`（工作中）、`Stop`（完成）、`Notification`（需要操作） | `prompt` / `last_assistant_message` → transcript 最后一条 assistant 文本 |
| Codex（CLI + 桌面端 / ChatGPT Work） | `~/.codex/hooks.json` + 日志监听（`watch` 双通道自动去重） | `UserPromptSubmit` / `task_started`（工作中）、`Stop` / `task_complete`（完成）、`turn_aborted`（取消）、`PermissionRequest` | `prompt` / `last_assistant_message` / `payload.last_agent_message` |
| Antigravity | `~/.gemini/config/hooks.json`（具名 hook `notiheader`） | `PreInvocation`（工作中）、`Stop`（`fullyIdle=true` 完成，`USER_CANCELED` 静默清除） | `lastUserInput` / transcript 最后一条 `PLANNER_RESPONSE.content` |
| WorkBuddy | `~/.workbuddy/settings.json` 的 `hooks` | `UserPromptSubmit`（工作中）、`Stop`、`Notification`、`PermissionRequest` | `prompt` / `message` → transcript 最后一条 assistant `content[*].text` |
| 豆包工作 (DoubaoWork) | 日志监听（`watch` 插件字段） | `role="user"`（工作中）、不含 `tool_calls` 的 `role="assistant"`（完成） | `content` 字段文本 |
| 千问 (Qianwen.app) | 日志监听（`watch` 插件字段） | `turn_started`（工作中）、`turn_completed`（`status=completed` 完成，取消/失败状态清除） | `payload.assistantText` |
| Muse (Meta Endo) | 快照监听（`watch.format = "muse-transcript"`） | 新用户消息 / `isTextStreaming=true`（工作中）、助手回复完成（跳过 `presentationCarrier`）、取消状态清除 | `content` 字段文本 |
| 其他命令行工具 | `nh run -- doubao ...` 包一层 | 启动即「工作中」→ 正常退出即「完成/错误」，Ctrl+C / SIGTERM 即静默取消 | 命令名 + 退出码 + 耗时 |
| 任意脚本 | `nh notify --agent x --kind working\|completed --message "..."` 或直接 `curl` | 主动调用 | 传入的文字 |

**hook 安装原则**：
- 只**追加**带 `NotiHeader` 标记的条目，不改动其他工具（如 Coucou/NotchBuddy）已有的 hook。
- 写之前先备份为 `*.bak-notiheader`。
- 卸载时只删掉带标记的条目。
- 首次启动自动安装（仅限检测到已安装的工具），菜单里可以"重新安装 / 卸载"。

### 4.2 `nh hook` 做什么（要快，绝不阻塞 agent）

1. 读取 stdin 里的 hook JSON（最多等 1 秒）。
2. 采集启动上下文：`cwd`、`TERM_PROGRAM`、`__CFBundleIdentifier`、`ITERM_SESSION_ID`、`TERM_SESSION_ID`、`TMUX_PANE`、**进程链**（`sysctl` + `proc_pidpath`）、**tty**。
3. `POST http://127.0.0.1:<port>/v1/event`，超时 1 秒；App 没开就直接放弃。
4. 按插件描述打印 stdout（比如 Antigravity 要求输出合法 JSON `{}`），始终 `exit 0`。

### 4.3 点击定位

按下面的顺序找目标：

1. 在进程链里找所有 `.app` 宿主（例如 `iTerm.app`、`ChatGPT.app`、`Antigravity.app`、`Warp.app`）；如果其中有已知的终端，优先选终端。
2. 按应用类型处理（均先判断当前是否已在目标应用/会话，已在则不动作）：
   - **iTerm2**：若前台已是 iTerm2 且当前激活 session 的 `tty`/`unique id` 已匹配，则直接跳过；否则 AppleScript 切到对应窗口与标签页。
   - **Terminal.app**：同上，前台当前标签已匹配则跳过；否则切到对应标签页。
   - **支持会话 Deep Link 的桌面端**（WorkBuddy `workbuddy://chat/{sessionId}`、Codex 桌面端 `codex://threads/{sessionId}`，可在插件 JSON 用 `sessionDeepLink` 扩展）：若前台已在目标会话则跳过，否则直接通过 Deep Link 拉起并切换到对应会话。
   - **其他桌面端**（千问、豆包工作、Antigravity、Warp、Orca 等）：若前台已是该应用且窗口可见则跳过；否则统一通过 `NSWorkspace.openApplication`（LaunchServices）拉起并取消最小化/隐藏（避免 macOS 14+ 后台应用调用 `NSRunningApplication.activate` 被静默忽略）。
3. 兜底：用 `__CFBundleIdentifier` / `TERM_PROGRAM` 映射到应用，再不行就用插件里的 `bundleIDs`。

> tmux 场景下进程链会断在 tmux server，这时用 `__CFBundleIdentifier` 激活终端应用（不精确到 pane，后续可优化）。

### 4.4 刘海浮层

- 无边框 `NSPanel`（`nonactivatingPanel`），窗口层级高于菜单栏，在所有桌面、全屏应用里都显示。
- 尺寸：用 `NSScreen.safeAreaInsets.top` 和 `auxiliaryTopLeftArea / auxiliaryTopRightArea` 算出刘海宽高；无刘海屏幕使用一个虚拟的 200pt 宽度。
- 收起时只占硬件刘海自身尺寸（不覆盖左右菜单栏图标）；**鼠标悬停在刘海上约 110ms 自动展开最近提醒列表**（最多保留 12 条，支持点击跳回对应应用/会话、相对时间与一键清空）；移开鼠标自动收起。
- 收到新提醒时自动展开单行摘要卡片，几秒后收起；悬停卡片时暂停收起，也可直接点击「历史(N)」切到完整最近记录。
- 颜色：完成=绿色 ✓，需要操作=橙色 🔔，出错=红色。
- 交互：点击 → 定位并收起；鼠标悬停时暂停自动收起；同时来多条时排队，并显示 "+N"。
- 声音：`NSSound(named:)`，完成默认 `Glass`，需要操作默认 `Funk`，可以关闭。

---

## 5. 插件机制（可扩展）

每个 AI 工具对应一份 `AgentSpec`（JSON）。内置插件见 `BuiltinAgents.swift`；用户插件放在
`~/Library/Application Support/NotiHeader/agents/*.json`，`id` 相同时会覆盖内置的。

```jsonc
{
  "id": "grok",                       // 唯一 id
  "name": "Grok",                     // 显示名
  "icon": "bolt",                     // SF Symbol
  "color": "#E5E5E5",
  "commands": ["grok"],               // nh run 时自动识别
  "bundleIDs": ["ai.x.grok"],         // 点击定位的兜底应用
  "hook": {                           // 可选：工具支持 hook 时填写
    "installer": null,                // 内置安装器名，或 null 表示手动接入
    "eventField": "hook_event_name",  // payload 里事件名所在字段
    "events": { "Stop": "completed", "Notification": "attention" },
    "summaryFields": ["last_assistant_message"],
    "transcript": { "pathField": "transcript_path", "match": {"type": "assistant"}, "textPath": "message.content[*].text" },
    "fallbackFields": ["prompt"],
    "skipWhen": [ { "path": "stop_hook_active", "equals": true } ],
    "projectField": "cwd",
    "stdout": ""
  },
  "usage": {                          // 可选：token 统计
    "collector": "jsonl",             // 通用 JSONL 采集器
    "glob": ["~/.grok/sessions/**/*.jsonl"],
    "match": { "type": "usage" },
    "fields": {
      "id": "{file}#{offset}", "timestamp": "ts", "model": "model", "project": "cwd",
      "input": "usage.input_tokens", "output": "usage.output_tokens",
      "cacheRead": "usage.cache_read", "cacheWrite": "usage.cache_write"
    }
  }
}
```

**按扩展难度分三档**：
1. **零代码**：不管什么工具都能用 `nh run -- <cmd>` 获得完成提醒；用 `nh notify` / `nh usage` 或 `curl` 主动上报。
2. **只写 JSON**：工具支持 hook，或者日志是 JSONL → 写一个插件 JSON。
3. **写一点 Swift**：日志格式特殊（例如 Codex 只给累计值，要算差值）→ 实现 `UsageCollector` 协议，并调用 `CollectorFactory.register("name")` 注册；新的 hook 配置格式 → 新增一个 `HookInstaller`。

---

## 6. token 统计

### 6.1 数据来源（只读本地日志，参考 ccusage）

| 工具 | 日志位置 | 解析要点 |
| --- | --- | --- |
| Claude Code | `~/.claude/projects/**/*.jsonl` | `type=assistant` 的 `message.usage`；按 `message.id:requestId` 去重；跳过 `<synthetic>` |
| Codex | `~/.codex/sessions/**/*.jsonl(.zst)`、`archived_sessions` | 取 `token_count.total_token_usage` 和上一次的**差值**；`input` 里包含缓存，需要减去 `cached_input_tokens`；模型和目录取自 `turn_context`；历史压缩文件通过 `zstd -dc` 流式解压 |
| Antigravity | `~/.gemini/antigravity*/brain/*/.system_generated/logs/transcript.jsonl` | `type=PLANNER_RESPONSE` 的 `model / input_tokens / cache_read_tokens / output_tokens`；项目从 `conversation_summaries.db` 的 `workspace_uris` 查（子 agent 继承父会话） |
| WorkBuddy | `~/.workbuddy/projects/**/*.jsonl` | 通用 JSONL 采集器读取 `providerData.usage`（`inputTokens` 含 `cached_tokens`，自动扣减），按 `providerData.messageId` 去重 |

**统一口径**：`total = input(不含缓存) + output(含推理) + cacheRead + cacheWrite`。模型名会自动去除末尾的思考深度后缀（如 `-low`、`-medium`、`-high`、`-xhigh`、`-minimal`），同一模型不同思考深度合并统计。

### 6.2 采集方式

- **增量读取**：在 `file_state` 表里记录每个文件已读到的 offset、文件大小和修改时间；文件没变就跳过，有变化只读新增的完整行。
- **去重**：每条记录有稳定的 id，写入用 `UPSERT`，重复读取也不会重复计数。
- **触发时机**：定时（默认 120 秒）+ 收到"完成"事件后 3 秒再采一次。

### 6.3 存储（`~/Library/Application Support/NotiHeader/usage.sqlite`）

| 表 | 说明 |
| --- | --- |
| `usage` | 原始记录：`id, agent, model, project, ts, input, output, cache_read, cache_write, reasoning, total`，永久保留 |
| `daily_rollup` | 每天 0 点写入前一天的 `agent × model × project` 汇总（可以重复执行） |
| `file_state` | 采集器的增量读取状态 |
| `kv` | 上报水位等杂项 |

### 6.4 展示

- **菜单栏**：今日 token 总量（每天 0 点归零）。
- **统计窗口**（Swift Charts）：
  - 时间：日（24 小时柱状图）/ 周（7 天）/ 月（按天）/ 全部历史，可以前后翻页。
  - 分组：工具 / 模型 / 项目（堆叠柱状图 + 明细表）。
- **命令行**：`nh stats --period day|week|month|all --by agent|model|project`。

### 6.5 上报（可选）

设置里填写 `reportURL`（和可选的 Bearer token）后，每 N 分钟（默认 15）上报一次：

```json
POST <reportURL>
{
  "device": "MacBook-Pro",
  "generatedAt": "2026-12-10T10:00:00Z",
  "buckets": [
    { "hourStart": "2026-12-10T09:00:00Z", "agent": "codex", "model": "gpt-6-luna",
      "project": "/Users/me/proj", "input": 1200, "output": 300, "cacheRead": 9000, "cacheWrite": 0, "total": 10500, "calls": 4 }
  ]
}
```

- 按小时分桶，每次都把"上次水位 − 2 小时"到现在的数据整段重发；服务端按 `(device, hourStart, agent, model, project)` 做 **upsert**，这样后到的数据也能被修正。
- 上报成功后才更新水位。
- 支持**一次性全量历史回填**（设置页「一次性上报全部历史」或 `nh report --all`）：先全量采集本地日志，再将库内所有历史小时汇总按每批 500 条分批 POST（`mode: "backfill"`）。

---

## 7. 本地接口（App ↔ nh）

App 监听 `127.0.0.1:47321`（实际端口写在 `~/Library/Application Support/NotiHeader/port`）。

| 方法 | 路径 | 用途 |
| --- | --- | --- |
| `GET` | `/v1/health` | 检查 App 是否在运行 |
| `POST` | `/v1/event` | 发送 `HookEnvelope`（来自 hook / notify / run） |
| `POST` | `/v1/usage` | 主动上报 `UsageRecord` 或数组（给没有日志文件的工具用） |

> 只监听 127.0.0.1，不对外开放。

---

## 8. 路线图

| 里程碑 | 内容 |
| --- | --- |
| M1 核心库 | 数据模型、插件描述、SQLite、采集器、hook 安装器 |
| M2 nh 命令行 | `hook / run / notify / usage / stats / install / uninstall / collect` |
| M3 App 提醒 | 本地 HTTP 服务、事件处理、刘海浮层、提示音、点击定位 |
| M4 App 统计 | 菜单栏今日用量、统计窗口、设置页、0 点刷新、定时采集、上报 |
| M5 打包与开源 | `build-app.sh`、README、ADDING_AGENT.md、GitHub Actions 构建、发布 Release |
| 以后 | 费用估算、tmux pane 定位、Gemini CLI / Qwen Code 的 hook 接入、开机自启（SMAppService） |

---

## 9. 风险与注意事项

- **日志格式不是公开 API**：Codex、Antigravity 的日志字段可能随版本变化，采集器要容错（跳过解析失败的行），并在 PROGRESS 里记录验证过的版本。
- **AppleScript 权限**：第一次定位 iTerm/Terminal 时 macOS 会弹出"自动化"授权。
- **激活其他应用**：macOS 14 起后台应用激活别的应用受限，所以用 `NSWorkspace.openApplication(..., activates: true)`。
- **hook 必须快**：`nh hook` 网络超时 1 秒，无论如何都 `exit 0`，不能卡住 agent。
- **隐私**：所有数据只在本地；只有用户主动配置后才上报，而且只上报汇总数字，不上报对话内容。
