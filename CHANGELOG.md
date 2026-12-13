# Changelog

All notable changes to NotiHeader will be documented in this file.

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
