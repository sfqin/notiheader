#!/usr/bin/env bash
# Offline identity guard for two already-extracted release bundles. Does not install,
# verify an archive's EdDSA signature, check notarization or query permissions.
set -euo pipefail
if [[ $# != 2 ]]; then
  printf 'Usage: %s <trusted-baseline.app> <verified-candidate.app>\n' "$0" >&2
  exit 2
fi
for app in "$@"; do
  /usr/bin/codesign --verify --deep --strict "$app"
  for object in "$app" "$app/Contents/MacOS/nh"; do
    meta=$(/usr/bin/codesign -dv --verbose=4 "$object" 2>&1)
    if ! grep -q '^Authority=Developer ID Application:' <<< "$meta"; then
      echo "Rejected: ordinary production update requires Developer ID Application." >&2
      exit 13
    fi
    if ! grep -q 'flags=.*(runtime' <<< "$meta" && ! grep -q 'flags=.*[, (]runtime[),]' <<< "$meta"; then
      echo "Rejected: a production executable does not use Hardened Runtime." >&2
      exit 14
    fi
  done
done
for rel in '' '/Contents/MacOS/nh'; do
  previous=$(/usr/bin/codesign -dr - "$1$rel" 2>&1 | sed -n 's/^designated => //p')
  candidate=$(/usr/bin/codesign -dr - "$2$rel" 2>&1 | sed -n 's/^designated => //p')
  if [[ -z "$previous" || "$previous" != "$candidate" ]]; then
    echo "Rejected: designated requirement changed for ${rel:-main application}." >&2
    exit 15
  fi
  for object in "$1$rel" "$2$rel"; do
    meta=$(/usr/bin/codesign -dv --verbose=4 "$object" 2>&1)
    id=io.notiheader.app
    if [[ -n "$rel" ]]; then id=io.notiheader.app.nh; fi
    if ! grep -Fxq "Identifier=$id" <<< "$meta"; then
      echo "Rejected: unexpected signing identifier for ${rel:-main application}." >&2
      exit 16
    fi
  done
done
echo "Local signature and identity checks passed. Separately verify archive signature, notarization, eligibility and actual permission continuity."
