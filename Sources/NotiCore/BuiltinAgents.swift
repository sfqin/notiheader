import Foundation

/// Built-in agent plugins. Each entry uses exactly the same JSON schema as user plugins
/// in ~/Library/Application Support/NotiHeader/agents/*.json, so they double as examples.
public enum BuiltinAgents {
    public static let json: [String] = [
        // ───────────────────────── Claude Code ─────────────────────────
        #"""
        {
          "id": "claude-code", "name": "Claude Code", "icon": "asterisk", "color": "#D97757",
          "bundleIDs": ["com.anthropic.claudefordesktop"],
          "commands": ["claude"],
          "hook": {
            "installer": "claude-settings",
            "eventField": "hook_event_name",
            "events": { "UserPromptSubmit": "working", "Stop": "completed", "Notification": "attention", "SessionEnd": "cancelled", "SubagentStop": "ignore" },
            "summaryFields": ["last_assistant_message", "message"],
            "transcript": { "pathField": "transcript_path", "match": { "type": "assistant" }, "textPath": "message.content[*].text" },
            "fallbackFields": ["prompt"],
            "skipWhen": [
              { "path": "stop_hook_active", "equals": true },
              { "path": "notification_type", "equals": "auth_success" },
              { "path": "notification_type", "equals": "idle_prompt" }
            ],
            "projectField": "cwd", "sessionField": "session_id", "stdout": "", "timeout": 10
          },
          "usage": {
            "collector": "jsonl",
            "glob": ["~/.claude/projects/**/*.jsonl", "~/.config/claude/projects/**/*.jsonl"],
            "match": { "type": "assistant" },
            "projectResolver": "claude-code",
            "skipModels": ["<synthetic>"],
            "fields": {
              "id": "{message.id}:{requestId}", "timestamp": "timestamp", "model": "message.model", "project": "cwd",
              "input": "message.usage.input_tokens", "output": "message.usage.output_tokens",
              "cacheRead": "message.usage.cache_read_input_tokens", "cacheWrite": "message.usage.cache_creation_input_tokens"
            }
          }
        }
        """#,
        // ───────────────────────── Codex (CLI + Desktop) ─────────────────────────
        #"""
        {
          "id": "codex", "name": "Codex", "icon": "chevron.left.forwardslash.chevron.right", "color": "#10A37F",
          "bundleIDs": ["com.openai.codex", "com.openai.chat"],
          "sessionDeepLink": "codex://threads/{sessionId}",
          "commands": ["codex"],
          "hook": {
            "installer": "codex-hooks",
            "eventField": "hook_event_name",
            "events": { "UserPromptSubmit": "working", "Stop": "completed", "PermissionRequest": "attention", "Interrupt": "cancelled", "SessionEnd": "cancelled" },
            "summaryFields": ["last_assistant_message"],
            "transcript": { "pathField": "transcript_path", "match": { "type": "event_msg", "payload.type": "agent_message" }, "textPath": "payload.message" },
            "fallbackFields": ["prompt"],
            "skipWhen": [
              { "path": "stop_hook_active", "equals": true },
              { "path": "notification_type", "equals": "auth_success" },
              { "path": "notification_type", "equals": "idle_prompt" }
            ],
            "projectField": "cwd", "sessionField": "session_id", "stdout": "", "timeout": 10
          },
          "watch": {
            "glob": ["~/.codex/sessions/*/*/*/rollout-*.jsonl"],
            "match": { "type": "event_msg", "payload.type": "task_complete" },
            "textPath": "payload.last_agent_message",
            "startMatch": { "type": "event_msg", "payload.type": "task_started" },
            "cancelMatch": { "type": "event_msg", "payload.type": "turn_aborted" },
            "sessionIDPattern": "rollout-[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}-[0-9]{2}-[0-9]{2}-([0-9a-f-]+)\\.jsonl$"
          },
          "usage": {
            "collector": "codex",
            "glob": [
              "~/.codex/sessions/**/*.jsonl",
              "~/.codex/sessions/**/*.jsonl.zst",
              "~/.codex/archived_sessions/**/*.jsonl",
              "~/.codex/archived_sessions/**/*.jsonl.zst"
            ]
          }
        }
        """#,
        // ───────────────────────── Antigravity (Desktop / CLI / IDE) ─────────────────────────
        #"""
        {
          "id": "antigravity", "name": "Antigravity", "icon": "sparkles", "color": "#4C8DF6",
          "bundleIDs": ["com.google.antigravity"],
          "commands": ["agy", "antigravity"],
          "hook": {
            "installer": "antigravity-hooks",
            "eventField": "hookEventName",
            "events": { "PreInvocation": "working", "Stop": "completed" },
            "transcript": { "pathField": "transcriptPath", "match": { "type": "PLANNER_RESPONSE" }, "textPath": "content" },
            "fallbackFields": ["lastUserInput"],
            "skipWhen": [
              { "path": "fullyIdle", "equals": false },
              { "path": "continuationActive", "equals": true }
            ],
            "filter": "antigravity-subagent",
            "projectField": "cwd", "sessionField": "conversationId", "stdout": "{}", "timeout": 10
          },
          "usage": {
            "collector": "jsonl",
            "glob": [
              "~/.gemini/antigravity/brain/*/.system_generated/logs/transcript.jsonl",
              "~/.gemini/antigravity-cli/brain/*/.system_generated/logs/transcript.jsonl",
              "~/.gemini/antigravity-ide/brain/*/.system_generated/logs/transcript.jsonl",
              "~/Library/Application Support/orca/agy-sessions/*/brain/*/.system_generated/logs/transcript.jsonl"
            ],
            "match": { "type": "PLANNER_RESPONSE" },
            "projectResolver": "antigravity", "rescan": true,
            "fields": {
              "id": "{file}#{step_index}", "timestamp": "created_at", "model": "model",
              "input": "input_tokens", "output": "output_tokens",
              "cacheRead": "cache_read_tokens", "cacheWrite": "cache_write_tokens"
            }
          }
        }
        """#,
        // ───────────────────────── WorkBuddy ─────────────────────────
        #"""
        {
          "id": "workbuddy", "name": "WorkBuddy", "icon": "person.2", "color": "#00B96B",
          "bundleIDs": ["com.tencent.workbuddy.mac"],
          "sessionDeepLink": "workbuddy://chat/{sessionId}",
          "commands": ["workbuddy"],
          "hook": {
            "installer": "workbuddy-settings",
            "eventField": "hook_event_name",
            "events": { "UserPromptSubmit": "working", "Stop": "completed", "Notification": "attention", "PermissionRequest": "attention", "SessionEnd": "cancelled", "SubagentStop": "ignore" },
            "summaryFields": ["message"],
            "transcript": { "pathField": "transcript_path", "match": { "type": "message", "role": "assistant" }, "textPath": "content[*].text" },
            "fallbackFields": ["prompt"],
            "skipWhen": [
              { "path": "stop_hook_active", "equals": true },
              { "path": "notification_type", "equals": "auth_success" },
              { "path": "notification_type", "equals": "idle_prompt" }
            ],
            "projectField": "cwd", "sessionField": "session_id", "stdout": "", "timeout": 10
          },
          "usage": {
            "collector": "jsonl",
            "glob": ["~/.workbuddy/projects/**/*.jsonl"],
            "fields": {
              "id": "{providerData.messageId}",
              "timestamp": "timestamp",
              "model": "providerData.model",
              "project": "cwd",
              "input": "providerData.usage.inputTokens",
              "output": "providerData.usage.outputTokens",
              "cacheRead": "providerData.usage.inputTokensDetails[0].cached_tokens",
              "reasoning": "providerData.usage.outputTokensDetails[0].reasoning_tokens",
              "inputIncludesCache": true
            }
          }
        }
        """#,
        // ───────────────────────── CodeBuddy CLI (WorkBuddy CLI) ─────────────────────────
        #"""
        {
          "id": "codebuddy", "name": "CodeBuddy CLI", "icon": "terminal", "color": "#00B96B",
          "commands": ["codebuddy", "cbc"],
          "hook": {
            "installer": "codebuddy-settings",
            "eventField": "hook_event_name",
            "events": { "UserPromptSubmit": "working", "Stop": "completed", "Notification": "attention", "PermissionRequest": "attention", "SessionEnd": "cancelled", "SubagentStop": "ignore" },
            "summaryFields": ["last_assistant_message", "message"],
            "transcript": { "pathField": "transcript_path", "match": { "type": "message", "role": "assistant" }, "textPath": "content[*].text" },
            "fallbackFields": ["prompt"],
            "skipWhen": [
              { "path": "stop_hook_active", "equals": true },
              { "path": "notification_type", "equals": "auth_success" },
              { "path": "notification_type", "equals": "idle_prompt" }
            ],
            "projectField": "cwd", "sessionField": "session_id", "stdout": "", "timeout": 10
          },
          "usage": {
            "collector": "jsonl",
            "glob": ["~/.codebuddy/projects/**/*.jsonl"],
            "fields": {
              "id": "{providerData.messageId}",
              "timestamp": "timestamp",
              "model": "providerData.model",
              "project": "cwd",
              "input": "providerData.usage.inputTokens",
              "output": "providerData.usage.outputTokens",
              "cacheRead": "providerData.usage.inputTokensDetails[0].cached_tokens",
              "reasoning": "providerData.usage.outputTokensDetails[0].reasoning_tokens",
              "inputIncludesCache": true
            }
          }
        }
        """#,
        // ───────────────────────── OpenCode (CLI + Orca) ─────────────────────────
        #"""
        {
          "id": "opencode", "name": "OpenCode", "icon": "terminal", "color": "#F59E0B",
          "bundleIDs": ["ai.opencode.desktop", "dev.opencode.desktop"],
          "commands": ["opencode"],
          "hook": {
            "installer": "opencode-plugin",
            "eventField": "hook_event_name",
            "events": {
              "SessionBusy": "working",
              "SessionIdle": "completed",
              "PermissionRequest": "attention",
              "AskUserQuestion": "attention",
              "SessionCancelled": "cancelled"
            },
            "summaryFields": ["last_assistant_message", "message"],
            "fallbackFields": ["prompt"],
            "projectField": "cwd", "sessionField": "session_id", "stdout": "", "timeout": 10
          },
          "usage": {
            "collector": "opencode",
            "glob": ["~/.local/share/opencode/opencode.db"]
          }
        }
        """#,
        // ───────────────────────── 豆包工作 (DoubaoWork) ─────────────────────────
        #"""
        {
          "id": "doubao", "name": "豆包工作", "icon": "bubble.left.and.bubble.right", "color": "#3C7CFF",
          "bundleIDs": ["com.work.pc.doubao", "com.bot.pc.doubao"],
          "commands": ["doubao"],
          "watch": {
            "glob": [
              "~/Library/Application Support/DoubaoWork/Default/.doubaowork/agent_mode/workspace/.sessions/*/agents/*/system/trajectory.jsonl"
            ],
            "match": { "role": "assistant" },
            "skipIfPresent": ["tool_calls"],
            "textPath": "content",
            "startMatch": { "role": "user" },
            "startTextPath": "content",
            "sessionIDPattern": "/\\.sessions/([^/]+)/"
          }
        }
        """#,
        // ───────────────────────── 千问 (Qianwen.app / Qwen CLI) ─────────────────────────
        #"""
        {
          "id": "qwen", "name": "千问", "icon": "cloud", "color": "#615CED",
          "bundleIDs": ["com.alibaba.tongyi"],
          "commands": ["qwen"],
          "watch": {
            "glob": [
              "~/Library/Application Support/Qianwen/qwen-agent/*/projects/*/sessions/*/thread-events.jsonl"
            ],
            "match": { "type": "turn_completed", "payload.status": "completed" },
            "textPath": "payload.assistantText",
            "startMatch": { "type": "turn_started" },
            "cancelMatches": [
              { "type": "turn_completed", "payload.status": "cancelled" },
              { "type": "turn_completed", "payload.status": "canceled" },
              { "type": "turn_completed", "payload.status": "aborted" },
              { "type": "turn_completed", "payload.status": "interrupted" },
              { "type": "turn_completed", "payload.status": "stopped" },
              { "type": "turn_completed", "payload.status": "failed" },
              { "type": "turn_cancelled" },
              { "type": "turn_aborted" }
            ],
            "sessionIDPattern": "/sessions/([^/]+)/"
          },
          "usage": {
            "collector": "jsonl",
            "glob": [
              "~/Library/Application Support/Qianwen/qwen-agent/*/projects/*/sessions/*/usage.jsonl"
            ],
            "fields": {
              "id": "{providerRequestId}",
              "timestamp": "timestamp",
              "model": "modelKey",
              "input": "usage.input",
              "output": "usage.output",
              "cacheRead": "usage.cacheRead",
              "cacheWrite": "usage.cacheWrite"
            }
          }
        }
        """#,
        // ───────────────────────── Muse (Meta Endo Desktop) ─────────────────────────
        #"""
        {
          "id": "muse", "name": "Muse", "icon": "wand.and.stars", "color": "#8B5CF6",
          "bundleIDs": ["com.meta.endo"],
          "watch": {
            "format": "muse-transcript",
            "glob": ["~/Library/Caches/com.meta.endo/HatchEmbedDurableCache/*-transcript.json"],
            "match": {},
            "textPath": "content"
          }
        }
        """#,
        // ───────────────────────── Generic CLIs (use `nh run` / `nh notify` / `nh usage`) ─────────────────────────
        ##"{ "id": "gemini-cli", "name": "Gemini CLI", "icon": "diamond", "color": "#8AB4F8", "commands": ["gemini"] }"##,
        ##"{ "id": "grok", "name": "Grok", "icon": "bolt", "color": "#E5E5E5", "commands": ["grok"] }"##,
        ##"{ "id": "shell", "name": "命令", "icon": "terminal", "color": "#8E8E93" }"##,
    ]
}
