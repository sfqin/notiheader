<div align="center">

# NotiHeader

**Lightweight macOS Notch alerts & local Token analytics dashboard for AI coding assistants**

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple)](https://www.apple.com/macos/)
[![Swift 6.0+](https://img.shields.io/badge/Swift-6.0%2B-F05138?logo=swift&logoColor=white)](https://swift.org/)
[![Zero Dependencies](https://img.shields.io/badge/dependencies-0-brightgreen)](#architecture)
[![Release](https://img.shields.io/github/v/release/sfqin/notiheader?color=2B7FFF)](https://github.com/sfqin/notiheader/releases/latest)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

[简体中文](README.md) · [English](README.en.md)

</div>

---

## 🎬 Demo

https://github.com/user-attachments/assets/aec6db07-5125-4f5f-b722-56511ac5a197

<p align="center">
  <a href="https://github.com/sfqin/notiheader/releases/latest">⬇ Download Latest Release</a>
</p>

---

## 📊 Local Token Usage Analytics

- **Automatic Local Collection**: Incrementally parses local logs and databases from supported AI tools into SQLite (`.jsonl`, Codex `.jsonl.zst` archives, and OpenCode SQLite WAL) with deduplication and delta tracking.
- **Unified Dark Bento Dashboard**: Token analytics and settings live in one unified window with a collapsible sidebar and instant **Chinese / English** switching. Closing the window hides the Dock icon while keeping the menu bar and notch overlay running.
- **Multi-Dimensional Insights**:
  - Switch across **Today (hourly) / Daily / Monthly / All** ranges with interactive hover tooltips on Swift Charts bars;
  - Group by **Agent / Model / Project** with input/output/cache hit rate and share breakdowns; chart legend order and colors are locked by total usage to match the table below;
  - **2-Level Project → Model Breakdown & Path Tooltips**: Click any project row under Project Breakdown to expand its per-model usage sorted from highest to lowest; hover over a project to reveal its **absolute path** tooltip (plus the full name when truncated; truncated model names also show full names on hover);
  - **Smart Project Attribution**: Unifies unknown/temp paths and attributes Claude Code subagents, OpenCode child sessions, and linked Git worktrees back to the parent repository;
  - Menu bar displays today's live token total with automatic midnight rollups.
- **Local-First with Optional Remote Sync**: 100% local by default; optionally configure an HTTPS endpoint in Settings to sync hourly aggregated buckets (project paths anonymized to basenames by default).

---

## 🔔 Primary-Display Notch Alerts

- **Focused on Your Primary Display**: Fits the hardware notch on MacBooks (or a top-center capsule on non-notch primary screens) without cluttering external monitors.
- **4-State Status & Custom Chimes**: Distinguishes Working (mini spinner + soft chime), Completed (synthesized chime with adjustable duration & volume), Attention, and Error, while filtering noisy auth/idle/background-prediction events.
- **Hover History Tray**: Hover the top-center of your primary display to inspect active working sessions and the 5 most recent alerts.
- **Host App Icon + Model Badge**: When running agents inside **Orca, Warp, iTerm2, Terminal, or Cursor**, shows the host app icon with a bottom-left model/provider badge (Gemini, Claude, Codex, OpenCode, CodeBuddy, etc.), and opens the source on click. Native Codex Desktop / WorkBuddy links, iTerm2 pane reveal, and Orca CLI chat/workspace/terminal routing are preferred when the local destination can be identified; otherwise activation only. Supported per-app Accessibility targets (**Antigravity / Qianwen / Orca multi-tab switching**) use existing macOS per-app grants automatically. Without an applicable grant, NotiHeader only opens the source (or switches to the Orca workspace); there is no second switch or permission request. See the [routing and verification notes](docs/NATIVE-SESSION-JUMPS.md).

---

## 🤖 Supported AI Agents

| AI Tool | Alerts | Local Token Tracking | Notes |
| --- | :---: | :---: | --- |
| **Antigravity** (Desktop / CLI / IDE / Orca) | Auto Hook ✅ | ✅ | Tracks `PreInvocation` / `Stop`, supports `~/.gemini/antigravity*` and Orca `agy-sessions` |
| **Codex** (CLI / Desktop / Orca) | Auto Hook + Log Watch ✅ | ✅ | Tracks hooks, `rollout-*.jsonl` and incremental usage, supports `.jsonl.zst` archives, and filters Orca background predictions. When subagents run, only the main thread shows progress and completion alerts. Approval requests and errors still appear. |
| **Claude Code** | Auto Hook ✅ | ✅ | Tracks `UserPromptSubmit` / `Stop` / `Notification`; attributes subagents to parent project directory |
| **OpenCode** (CLI / Orca) | Auto Plugin ✅ | ✅ | Installs `~/.config/opencode/plugins/notiheader.js` (v1/v2 & Orca compatible); collects `~/.local/share/opencode/opencode.db` |
| **WorkBuddy** (Desktop) | Auto Hook ✅ | ✅ | Integrates with `~/.workbuddy/settings.json`, supports `workbuddy://chat/{sessionId}` deep links |
| **CodeBuddy CLI** (WorkBuddy CLI) | Auto Hook ✅ | ✅ | Integrates with `~/.codebuddy/settings.json`, collects `~/.codebuddy/projects/**/*.jsonl` |
| **DoubaoWork** | [Private official Stop plugin](integrations/doubao-stop/README.md) | — | A compatible pinned single-Mac build handles verified Stop events automatically after plugin installation. No legacy log guesses. Cancellations or whole-turn failures without a Stop do not alert. Only opening the source app has been verified. |
| **Qwen (Qianwen.app)** | Log Watch ✅ | ✅ | Watches `thread-events.jsonl` start/complete/cancel events and collects `usage.jsonl` |
| **Muse** | Log Watch ✅ | — | Watches `*-transcript.json` snapshots |
| **Grok / Gemini CLI / Any CLI** | `nh run` / JSON Plugin | `nh usage` / JSON Plugin | See [docs/ADDING_AGENT.md](docs/ADDING_AGENT.md) |

---

## 🚀 Quick Start

- **Starting with v0.1.18, one `NotiHeader-v<version>-macos-universal.zip` supports Intel and Apple silicon, with a macOS 14.0 deployment target.** Native startup, notification IPC, usage persistence and restart passed on both GitHub macOS Sequoia 15.8.3 runner architectures. Runtime testing on macOS 14 and other physical Mac models is pending. The older v0.1.17 ZIP is arm64-only.
- The default public build is ad-hoc signed. Check for Updates offers a version-matched Universal download or GitHub release page for manual replacement. In-app installation and permission continuity depend on a separately configured trusted signing identity and Sparkle channel.
- **Swift 6.0+** (Command Line Tools is sufficient)

```bash
git clone https://github.com/sfqin/notiheader.git notiheader
cd notiheader

swift test --enable-swift-testing
./scripts/build-app.sh
open dist/NotiHeader.app
```

---

## 🏗️ Architecture

```text
Sources/
├── NotiCore/       # UI-free core library: AgentSpec, SQLite TokenStore, Collectors (JSONL / Codex / OpenCode),
│                   # LogWatcher, HookInstaller, EventProcessor, LocalIPC auth, UsageReporter, UpdateChecker, L10n
├── NotiHeader/     # macOS app: Primary-screen Notch UI, Unified Bento Dashboard & Settings (ZH/EN),
│                   # SoundPlayer, LocalHTTPServer, FocusJumper & AXSidebarNavigator
└── nh/             # Fast CLI helper: hook / run / notify / usage / collect / stats / install / report
```

---

## 🛠️ Local Development & Side-by-Side Debugging (Dev Mode)

When `/Applications/NotiHeader.app` (production) is already running on your Mac, you can develop and debug in **isolated Dev mode** side by side without touching production data, ports, or agent hooks:

| Aspect | Production | Dev Mode |
| :--- | :--- | :--- |
| App Bundle | `/Applications/NotiHeader.app` | `dist-dev/NotiHeader Dev.app` (or `swift run NotiHeader`) |
| Bundle ID | `io.notiheader.app` | `io.notiheader.app.dev` |
| Data Directory | `~/Library/Application Support/NotiHeader/` | `~/Library/Application Support/NotiHeader-Dev/` |
| Default IPC Port | `47321` | `47322` |
| Global AI Hooks | Auto-installed & synced | **Skipped** (never modifies production hook configs or `NotiHeader/bin/nh`) |
| Visual Markers | Subtle white notch border, `✨` menu bar icon, green status pill | **Amber border + `DEV` pill badge** on top notch alerts, history tray, main window, and `🔨 DEV` menu bar item |

Quick commands:

```bash
# 1. Fast Debug build & launch of NotiHeader Dev alongside production
./scripts/dev-app.sh

# 2. Take a WAL-safe snapshot of production usage.sqlite into NotiHeader-Dev, then launch
./scripts/dev-app.sh --sync-db

# 3. Send a test notification exclusively to the Dev instance (shows amber border + DEV badge)
NOTIHEADER_DEV=1 "dist-dev/NotiHeader Dev.app/Contents/MacOS/nh" notify --kind completed --message "Dev test alert"

# 4. Stop only NotiHeader Dev (production stays running)
./scripts/dev-app.sh --stop
```

> Tips:
> - While production is running alongside Dev, Dev stays at the **same top-center notch position** with a narrower `330pt` card (vs `430pt` production), amber border, `DEV` badge, and quick-close button, while yielding the idle center hover strip to production. Use `🔨 DEV` in the menu bar to toggle the Dev tray or send a Dev test alert anytime.
> - You can also route any build or `nh` invocation to an isolated profile via `NOTIHEADER_DEV=1` or `NOTIHEADER_DATA_DIR=/custom/path`.

---

## 🤝 Contributing & Submitting a PR

Contributions are warmly welcome—whether adding a new AI tool plugin, fixing a bug, polishing UI, or improving docs!

1. **Fork** the repository and clone it locally.
2. **Create a branch**: `git checkout -b feat/add-my-agent`
3. **Keep zero third-party dependencies** and add unit tests in `Tests/NotiCoreTests/NotiCoreTests.swift` for core logic changes.
4. **Verify locally**:
   ```bash
   swift test --enable-swift-testing
   ./scripts/build-app.sh
   ```
5. **Commit & Push**, then open a **Pull Request** describing your changes (attach screenshots/recordings for UI updates).

See [docs/ADDING_AGENT.md](docs/ADDING_AGENT.md) and [CONTRIBUTING.md](CONTRIBUTING.md) for more details.

---

## 📚 Documentation & License

- [Design Doc](docs/DESIGN.md) · [Adding an Agent](docs/ADDING_AGENT.md) · [Security Policy](SECURITY.md) · [Contributing](CONTRIBUTING.md) · [Changelog](CHANGELOG.md) · [MIT License](LICENSE)
