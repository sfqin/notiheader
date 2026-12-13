<div align="center">

# NotiHeader

**Lightweight macOS Notch alerts & local Token analytics dashboard for AI coding assistants**

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple)](https://www.apple.com/macos/)
[![Swift 6.0+](https://img.shields.io/badge/Swift-6.0%2B-F05138?logo=swift&logoColor=white)](https://swift.org/)
[![Zero Dependencies](https://img.shields.io/badge/dependencies-0-brightgreen)](#architecture)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

[简体中文](README.md) · [English](README.en.md)

</div>

---

## 🎬 Demo

> 📹 **Promo Video / GIF Placeholder**
>
> Drag and drop a 15–30s screen recording into GitHub's README editor (GitHub hosts and plays `.mp4` inline), or place `assets/demo.gif` in the repo and uncomment below:
>
> <!-- ![NotiHeader Demo](assets/demo.gif) -->

---

## 📊 Local Token Usage Analytics

- **Automatic Local Collection**: Incrementally parses local logs from supported AI tools into SQLite (including Codex `.jsonl.zst` archives), with deduplication and delta tracking.
- **Unified Dark Bento Dashboard**: Token analytics and settings live in one unified window with a collapsible sidebar. Closing the window hides the Dock icon while keeping the menu bar and notch overlay running.
- **Multi-Dimensional Insights**:
  - Switch across **Day (hourly) / Week / Month / All** ranges;
  - Group by **Agent / Model / Project** with Swift Charts trends, cache hit rate, and detailed breakdowns;
  - Menu bar displays today's live token total with automatic midnight rollups.
- **Optional Remote Sync**: 100% local by default; configure an HTTPS endpoint in Settings to sync hourly aggregated buckets (project paths anonymized to basenames by default).

---

## 🔔 Notch & Multi-Display Alerts

- **4-State Status**: Working (mini spinner + subtle chime), Completed (synthesized chime), Attention, and Error, with queuing (`+N`) and hover-to-pause.
- **Hover History Tray**: Hover the top-center of any screen to inspect active working sessions and recent alerts.
- **Multi-Display Native Support**: Fits the hardware notch on MacBooks and automatically provides an interactive top-center capsule & hover sensor on **external monitors**.
- **Host App Icon & Click-to-Focus**: Shows the real host app icon (Orca, iTerm2, Terminal, Warp, Cursor) and jumps directly back to the originating terminal tab, desktop deep link, or sidebar conversation.

---

## 🤖 Supported AI Agents

| AI Tool | Alerts | Local Token Tracking | Notes |
| --- | :---: | :---: | --- |
| **Antigravity** (Desktop / CLI / IDE / Orca) | Auto Hook ✅ | ✅ | Tracks `PreInvocation` / `Stop`, supports `~/.gemini/antigravity*` and Orca `agy-sessions` |
| **Codex** (CLI / Desktop) | Auto Hook + Log Watch ✅ | ✅ | Tracks hooks & `rollout-*.jsonl`, incremental deltas, `.jsonl.zst` archives |
| **Claude Code** | Auto Hook ✅ | ✅ | Tracks `UserPromptSubmit` / `Stop` / `Notification`, deduplicates by `message.id:requestId` |
| **WorkBuddy** (Desktop) | Auto Hook ✅ | ✅ | Integrates with `~/.workbuddy/settings.json`, supports `workbuddy://chat/{sessionId}` deep links |
| **CodeBuddy CLI** (WorkBuddy CLI) | Auto Hook ✅ | ✅ | Integrates with `~/.codebuddy/settings.json`, collects `~/.codebuddy/projects/**/*.jsonl` |
| **DoubaoWork** | Log Watch ✅ | — | Watches `trajectory.jsonl` with sidebar session jump |
| **Qianwen** | Log Watch ✅ | Ready (`usage.jsonl`) | Watches `thread-events.jsonl` start/complete/cancel events |
| **Muse** | Log Watch ✅ | — | Watches `*-transcript.json` snapshots |
| **Grok / Gemini CLI / Any CLI** | `nh run` / JSON Plugin | `nh usage` / JSON Plugin | See [docs/ADDING_AGENT.md](docs/ADDING_AGENT.md) |

---

## 🚀 Quick Start

- **macOS 14.0+** (Apple Silicon & Intel supported from source)
- **Swift 6.0+** (Command Line Tools is sufficient)

```bash
git clone <your-repo-url> notiheader
cd notiheader

swift test --enable-swift-testing
./scripts/build-app.sh
open dist/NotiHeader.app
```

---

## 🏗️ Architecture

```text
Sources/
├── NotiCore/       # UI-free core library: AgentSpec, SQLite TokenStore, Collectors, LogWatcher,
│                   # HookInstaller, EventProcessor, LocalIPC auth, UsageReporter, UpdateChecker
├── NotiHeader/     # macOS app: Multi-display Notch UI, Unified Bento Dashboard & Settings,
│                   # SoundPlayer, LocalHTTPServer, FocusJumper & AXSidebarNavigator
└── nh/             # Fast CLI helper: hook / run / notify / usage / collect / stats / install / report
```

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
