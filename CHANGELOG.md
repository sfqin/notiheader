# Changelog

All notable changes to NotiHeader will be documented in this file.

## [0.1.0] - 2026-12-11

### Added
- Notch overlay alerts with working / completed / attention / error states, hover history tray, and synthesized completion chimes.
- Click-to-focus jumping for iTerm2, Terminal.app, Orca, Antigravity, Codex, WorkBuddy, Qianwen, DoubaoWork, Muse, and standard desktop apps/terminals.
- Local SQLite token usage tracking with daily/weekly/monthly Swift Charts stats window and `nh` CLI (`hook`, `run`, `notify`, `usage`, `collect`, `stats`, `install`, `uninstall`, `report`, `health`).
- Declarative JSON plugin system (`~/Library/Application Support/NotiHeader/agents/*.json`) and non-destructive Hook Installer.
- Optional hourly HTTP reporting with `0600`-isolated Bearer tokens, HTTPS enforcement, and project basename anonymization.
- Per-install loopback IPC authentication (`X-NotiHeader-Token`) with browser `Origin` and `Host` validation.
