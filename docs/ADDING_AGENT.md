# 扩展新 AI 工具指南（Adding an Agent）

NotiHeader 的扩展分为三档，按目标工具的能力选择最简单的一档即可：

---

## 第一档：零代码（适用于通用 CLI 工具，如千问、Grok、WorkBuddy）

只要是命令行工具，无需任何配置，直接用 `nh run` 包装运行即可在结束时弹出刘海提醒：

```bash
nh run -- qwen "帮我总结这段日志"
nh run --agent grok -- grok "解释一下 Swift actor"
nh run --agent qwen -- qwen
```

如果该工具允许自定义脚本/回调，也可以直接调用：

```bash
# 发送刘海提醒
nh notify --agent grok --kind completed --message "代码审查已完成"

# 上报单次 token 消耗
nh usage --agent grok --model grok-4 --input 1200 --output 350 --project "$PWD"
```

---

## 第二档：只写一个 JSON 文件（支持 Hook 或 JSONL Token 日志）

把 JSON 文件放入：

```text
~/Library/Application Support/NotiHeader/agents/<your-agent>.json
```

添加或修改 JSON 后，退出并重新打开 NotiHeader；应用启动时会读取此目录（若 `id` 与内置工具相同，将覆盖内置定义）。

### 示例：接入一个假设的 `grok-cli`

```json
{
  "id": "grok",
  "name": "Grok",
  "icon": "bolt",
  "color": "#E5E5E5",
  "commands": ["grok"],
  "bundleIDs": ["ai.x.grok"],
  "hook": {
    "installer": null,
    "eventField": "event",
    "events": {
      "Stop": "completed",
      "PermissionRequest": "attention"
    },
    "summaryFields": ["last_message", "summary"],
    "transcript": {
      "pathField": "transcript_path",
      "match": { "role": "assistant" },
      "textPath": "content"
    },
    "fallbackFields": ["prompt"],
    "skipWhen": [
      { "path": "cancelled", "equals": true }
    ],
    "projectField": "cwd",
    "sessionField": "session_id",
    "stdout": ""
  },
  "usage": {
    "collector": "jsonl",
    "glob": ["~/.grok/sessions/**/*.jsonl"],
    "match": { "type": "assistant" },
    "fields": {
      "id": "{file}#{offset}",
      "timestamp": "timestamp",
      "model": "model",
      "project": "cwd",
      "input": "usage.input_tokens",
      "output": "usage.output_tokens",
      "cacheRead": "usage.cache_read_tokens",
      "cacheWrite": "usage.cache_write_tokens",
      "inputIncludesCache": false
    }
  }
}
```

然后在目标工具的 hook 配置里指向稳定路径：

```sh
"$HOME/Library/Application Support/NotiHeader/bin/nh" hook --agent grok --event Stop
```

### 字段速查

| 字段 | 说明 |
| --- | --- |
| `icon` | macOS SF Symbol 名称（如 `sparkles`、`bolt`、`terminal`） |
| `color` | 十六进制颜色（用于刘海图标底色） |
| `commands` | `nh run` 自动识别的可执行文件名 |
| `bundleIDs` | 点击刘海时的兜底激活应用 Bundle ID |
| `hook.events` | 原始事件名映射到 `completed` / `attention` / `error` / `info` / `ignore` |
| `hook.summaryFields` | 按优先级尝试提取一行摘要的 JSON 路径（支持 `a.b[0].c` 与 `a[*].text`） |
| `hook.stdout` | 某些工具要求 hook 输出合法 JSON（例如 Antigravity 填 `"{}"`） |
| `watch` | 无 hook 但有可靠 JSONL 生命周期记录的应用，可用 `glob` / `match` / `skipIfPresent` / `textPath` 声明监听。豆包工作不使用此路径，只收验真的[官方 Stop](../integrations/doubao-stop/README.md)。 |
| `usage.fields.id` | 去重 ID 模板，可用 JSON 路径或 `{file}`、`{offset}`、`{fileStem}` |
| `usage.fields.inputIncludesCache` | OpenAI 风格日志中 `input_tokens` 已包含缓存时设为 `true` |

更多完整范例可直接参考内置定义：[Sources/NotiCore/BuiltinAgents.swift](../Sources/NotiCore/BuiltinAgents.swift)。

---

## 第三档：写少量 Swift 代码（复杂日志格式或自动 Hook 安装器）

当工具的日志不是逐条独立记录（例如 Codex 只输出累计值、需要算增量差值），或者需要一键自动安装 hook 时：

1. **自定义采集器**：实现 `UsageCollector` 协议，并在 `CollectorFactory` 注册名称（参考 `Sources/NotiCore/Collectors.swift` 中的 `CodexCollector`）。
2. **自定义自动安装器**：在 `Sources/NotiCore/HookInstaller.swift` 中新增一个 `installer` 类型（要求：写前备份、按 `HookInstaller.marker` 幂等增删、绝不破坏第三方 hook）。
3. **补充单元测试**：在 `Tests/NotiCoreTests/NotiCoreTests.swift` 中添加覆盖用例并运行 `swift test`。
