# Contributing to NotiHeader

Thank you for your interest in contributing to NotiHeader!

## Development Setup

- macOS 14+
- Swift 6.0+ (Command Line Tools is sufficient; full Xcode is not required)

```bash
# Run unit tests
swift test

# Build release .app bundle (outputs to dist/NotiHeader.app)
./scripts/build-app.sh
```

## Adding Support for a New AI Tool

Most tools can be added declaratively with a JSON spec — see [docs/ADDING_AGENT.md](docs/ADDING_AGENT.md).

## Pull Request Guidelines

- Keep the project zero-dependency (system frameworks + SQLite3 only).
- Add unit tests in `Tests/NotiCoreTests/NotiCoreTests.swift` for new parsers, collectors, or security/matching logic.
- Ensure `swift test` and `./scripts/build-app.sh` pass cleanly before opening a PR.
