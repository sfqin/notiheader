# Security Policy

## Security Architecture

NotiHeader operates locally on macOS and follows a defense-in-depth design:

- **Local IPC (`127.0.0.1`)**: `NotiHeader.app` binds strictly to loopback (`127.0.0.1`) and generates a per-install random 256-bit token stored at `~/Library/Application Support/NotiHeader/token` (`0600`). Every mutating endpoint (`/v1/event`, `/v1/usage`) requires `X-NotiHeader-Token` and `Content-Type: application/json`, and rejects any request containing an `Origin` header or non-loopback `Host` header.
- **Secrets Storage**: Optional remote reporting Bearer tokens are stored in a dedicated `0600` file (`~/Library/Application Support/NotiHeader/.report-token`), separated from `config.json`. Non-loopback report endpoints must use `https://`.
- **Hook Installer**: Agent IDs and hook event names are strictly validated before generating shell commands. Existing third-party hooks are preserved and backed up (`.bak-notiheader`) before any modification.
- **Code Signing**: Local development builds via `scripts/build-app.sh` generate a per-machine self-signed certificate protected by a random password stored in your login Keychain. For public distribution, sign with an Apple Developer ID certificate (`SIGN_IDENTITY="Developer ID Application: ..."`) and notarize the bundle.

## Reporting a Vulnerability

If you discover a security vulnerability, please **do not** open a public issue. Instead, report it privately via GitHub Security Advisories or contact the maintainers directly with reproduction steps.
