#!/bin/bash
set -euo pipefail

# Pinned official distribution and digest:
# https://api.github.com/repos/sparkle-project/Sparkle/releases/tags/2.11.0
url=https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/Sparkle-2.11.0.tar.xz
expected=34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e
destination="${1:?Usage: prepare-sparkle.sh destination [archive]}"
mkdir -p "$destination"
archive="${2:-$destination/Sparkle-2.11.0.tar.xz}"
if [[ ! -e "$archive" && $# -eq 1 ]]; then
  /usr/bin/curl --proto '=https' --proto-redir '=https' --fail --location --silent --show-error --retry 1 --max-time 180 "$url" -o "$archive.partial"
  mv "$archive.partial" "$archive"
fi
actual="$(/usr/bin/shasum -a 256 < "$archive" | cut -d ' ' -f 1)"
[[ "$actual" == "$expected" ]] || { echo "Sparkle archive checksum mismatch" >&2; exit 3; }
# Extract into a newly created subdirectory only, preserving framework symlinks.
extraction="$(mktemp -d "$destination/sparkle-2.11.0.XXXXXX")"
tar -xf "$archive" -C "$extraction"
[[ -d "$extraction/Sparkle.framework" ]] || { echo "Unexpected official Sparkle archive layout" >&2; exit 3; }
printf '%s\n' "$extraction"
