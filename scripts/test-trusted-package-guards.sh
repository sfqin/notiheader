#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT
assert_reject() {
  local expected="$1"
  shift
  if "$@" >"$fixture/output" 2>&1; then
    cat "$fixture/output" >&2
    echo "Expected rejection: $expected" >&2
    exit 1
  fi
  grep -Fq "$expected" "$fixture/output" || { cat "$fixture/output" >&2; exit 1; }
  printf 'PASS: %s\n' "$expected"
}
assert_reject "Trusted updates require Developer ID Application signing" env NOTIHEADER_ENABLE_SPARKLE=1 NOTIHEADER_SIGNING_MODE=adhoc NOTIHEADER_OUT_DIR="$fixture/app" "$root/scripts/build-app.sh"
assert_reject "Use the SHA-1 identity selector" env NOTIHEADER_ENABLE_SPARKLE=1 NOTIHEADER_SIGNING_MODE=developer-id SIGN_IDENTITY='-' NOTIHEADER_OUT_DIR="$fixture/app" "$root/scripts/build-app.sh"
assert_reject "Selected Developer ID Application identity is not available" env NOTIHEADER_ENABLE_SPARKLE=1 NOTIHEADER_SIGNING_MODE=developer-id SIGN_IDENTITY=0000000000000000000000000000000000000000 NOTIHEADER_OUT_DIR="$fixture/app" "$root/scripts/build-app.sh"
printf 'corrupt archive\n' >"$fixture/archive"
assert_reject "Sparkle archive checksum mismatch" "$root/scripts/prepare-sparkle.sh" "$fixture/framework" "$fixture/archive"
[[ ! -e "$fixture/app/NotiHeader.app" ]] || { echo "An invalid configuration produced an app!" >&2; exit 1; }
