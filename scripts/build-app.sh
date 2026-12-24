#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="NotiHeader"
VERSION="${VERSION:-0.1.24}"
BUILD_NUMBER="${BUILD_NUMBER:-38}"
if [ -z "${GITHUB_REPO:-}" ]; then
  ORIGIN_URL="$(git -C "$ROOT_DIR" remote get-url origin 2>/dev/null || true)"
  if [[ "$ORIGIN_URL" =~ github\.com[:/]([^/]+/[^/.]+)(\.git)?$ ]]; then
    GITHUB_REPO="${BASH_REMATCH[1]}"
  else
    GITHUB_REPO=""
  fi
fi
# Stage outside the active app; code-signing errors cannot overwrite an installed build.
OUT_DIR="${NOTIHEADER_OUT_DIR:-$ROOT_DIR/dist}"
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
FINAL_BUNDLE="$OUT_DIR/${APP_NAME}.app"
STAGE_DIR="$(mktemp -d "$OUT_DIR/.notiheader-stage.XXXXXX")"
PREVIOUS_DIR=""
cleanup_stage() {
  # On a normal interruption between the two renames, restore the old app.
  if [[ ! -e "$FINAL_BUNDLE" && -n "$PREVIOUS_DIR" && -d "$PREVIOUS_DIR/${APP_NAME}.app" ]]; then
    mv "$PREVIOUS_DIR/${APP_NAME}.app" "$FINAL_BUNDLE" || true
  fi
  rm -rf "$STAGE_DIR"
}
trap cleanup_stage EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
APP_BUNDLE="$STAGE_DIR/${APP_NAME}.app"

is_running_at_destination() {
  local pid
  for pid in $(pgrep -x NotiHeader || true); do
    if [[ "$(ps -p "$pid" -o comm= 2>/dev/null || true)" == "$FINAL_BUNDLE/Contents/MacOS/NotiHeader" ]]; then
      return 0
    fi
  done
  return 1
}
if is_running_at_destination; then
  echo "NotiHeader is running from this destination. Build into a different NOTIHEADER_OUT_DIR." >&2
  exit 2
fi

# Trusted public and single-Mac builds are opt-in and cannot be signed ad hoc.
SPARKLE_ENABLED="${NOTIHEADER_ENABLE_SPARKLE:-0}"
SIGN_MODE="${NOTIHEADER_SIGNING_MODE:-adhoc}"
if [[ "$SPARKLE_ENABLED" != 0 && "$SPARKLE_ENABLED" != 1 ]]; then
  echo "NOTIHEADER_ENABLE_SPARKLE must be 0 or 1." >&2
  exit 2
fi
if [[ "$SPARKLE_ENABLED" == 1 ]]; then
  [[ "$SIGN_MODE" == developer-id || "$SIGN_MODE" == local-sparkle ]] || { echo "Trusted updates require Developer ID Application signing or explicit local-sparkle signing." >&2; exit 2; }
  : "${SIGN_IDENTITY:?Provide an existing Developer ID Application identity hash.}"
  [[ "$SIGN_IDENTITY" =~ ^[a-fA-F0-9]{40}$ ]] || { echo "Use the SHA-1 identity selector from security find-identity." >&2; exit 2; }
  if [[ "$SIGN_MODE" == local-sparkle ]]; then
    : "${SIGN_KEYCHAIN:?Specify the dedicated NotiHeader local keychain path.}"
    profile="$HOME/Library/Application Support/NotiHeaderLocalUpdateV2"
    [[ "$SIGN_KEYCHAIN" == "$profile/signing.keychain-db" && -f "$SIGN_KEYCHAIN" && ! -L "$SIGN_KEYCHAIN" ]] || {
      echo "Local mode requires its dedicated keychain file." >&2; exit 2;
    }
    [[ "$(/usr/bin/stat -f '%u:%Lp' "$profile")" == "$(/usr/bin/id -u):700" && ! -L "$profile" ]] || {
      echo "Local profile must be a private directory owned by the user." >&2; exit 2;
    }
    pinned="$(cat "$profile/certificate.sha1")"
    [[ "$SIGN_IDENTITY" == "$pinned" && "$pinned" =~ ^[A-F0-9]{40}$ ]] || {
      echo "Local signing certificate differs from pinned profile." >&2; exit 2;
    }
    "$ROOT_DIR/scripts/prepare-local-signing.sh"
    identities="$(/usr/bin/security find-identity -p codesigning "$SIGN_KEYCHAIN")"
    grep -Eqi "[[:space:]]$SIGN_IDENTITY[[:space:]]" <<<"$identities" || {
      echo "Local signing identity not present in the dedicated keychain." >&2; exit 2;
    }
    feed="http://localhost:18745/appcast.xml"
    key="$(cat "$profile/sparkle-public.txt")"
  else
    identity_args=()
    if [[ -n "${SIGN_KEYCHAIN:-}" ]]; then identity_args+=("$SIGN_KEYCHAIN"); fi
    identities="$(/usr/bin/security find-identity -v -p codesigning ${identity_args[@]+"${identity_args[@]}"})"
    grep -Eqi "[[:space:]]$SIGN_IDENTITY[[:space:]]+\"Developer ID Application:" <<<"$identities" || {
      echo "Selected Developer ID Application identity is not available." >&2; exit 2;
    }
    feed="${NOTIHEADER_APPCAST_URL:?Provide an HTTPS appcast URL.}"
    key="${NOTIHEADER_SPARKLE_PUBLIC_KEY:?Provide a Sparkle public Ed25519 key.}"
    [[ "$feed" =~ ^https://[a-zA-Z0-9.-]+(:[0-9]+)?/[a-zA-Z0-9._/-]+$ ]] || {
      echo "Invalid HTTPS appcast URL." >&2; exit 2;
    }
  fi
  [[ "$key" =~ ^[A-Za-z0-9+/]{43}=$ ]] || { echo "Invalid public Ed25519 key format." >&2; exit 2; }
  sparkle_args=("$STAGE_DIR/updater")
  if [[ -n "${NOTIHEADER_SPARKLE_ARCHIVE:-}" ]]; then sparkle_args+=("$NOTIHEADER_SPARKLE_ARCHIVE"); fi
  SPARKLE_DIR="$("$ROOT_DIR/scripts/prepare-sparkle.sh" "${sparkle_args[@]}")"
fi

# Build each native product separately. Never derive release architecture from uname.
export MACOSX_DEPLOYMENT_TARGET=14.0
SDKROOT="$(/usr/bin/xcrun --sdk macosx --show-sdk-path)"
BUILD_FLAGS=(-c release --sdk "$SDKROOT"
  -Xswiftc -file-prefix-map -Xswiftc "$ROOT_DIR=."
  -Xswiftc -debug-prefix-map -Xswiftc "$HOME=/build"
  -Xcc "-ffile-prefix-map=$ROOT_DIR=.")
SCRATCH="${NOTIHEADER_SCRATCH_PATH:-$ROOT_DIR/.build/universal}"
if [[ -n "${NOTIHEADER_SWIFT_BUILD_SYSTEM:-}" ]]; then
  BUILD_FLAGS+=(--build-system "$NOTIHEADER_SWIFT_BUILD_SYSTEM")
fi
if [[ "$SPARKLE_ENABLED" == 1 ]]; then
  BUILD_FLAGS+=(-Xswiftc -DNOTIHEADER_SPARKLE -Xswiftc -F -Xswiftc "$SPARKLE_DIR"
                -Xlinker -F -Xlinker "$SPARKLE_DIR" -Xlinker -rpath -Xlinker '@loader_path/../Frameworks')
fi
cd "$ROOT_DIR"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
binary_dirs=()
for arch in arm64 x86_64; do
  flags=("${BUILD_FLAGS[@]}" --triple "$arch-apple-macosx14.0" --scratch-path "$SCRATCH/$arch")
  echo "==> Building native $arch products (macOS 14+)..."
  swift build "${flags[@]}"
  binary_dirs+=("$(swift build "${flags[@]}" --show-bin-path)")
done
for product in NotiHeader nh; do
  dest="$APP_BUNDLE/Contents/MacOS/$product"
  /usr/bin/lipo -create "${binary_dirs[0]}/$product" "${binary_dirs[1]}/$product" -output "$dest"
  /usr/bin/strip -S "$dest"
  chmod 755 "$dest"
done
if [ -f "$ROOT_DIR/Resources/AppIcon.icns" ]; then
  cp -f "$ROOT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi
if [ -d "$ROOT_DIR/Resources/AgentIcons" ]; then
  rm -rf "$APP_BUNDLE/Contents/Resources/AgentIcons"
  cp -R "$ROOT_DIR/Resources/AgentIcons" "$APP_BUNDLE/Contents/Resources/AgentIcons"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleExecutable</key>
  <string>NotiHeader</string>
  <key>CFBundleIdentifier</key>
  <string>io.notiheader.app</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>NotiHeader</string>
  <key>CFBundleDisplayName</key>
  <string>NotiHeader</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${BUILD_NUMBER}</string>
  <key>NotiHeaderGitHubRepo</key>
  <string>${GITHUB_REPO}</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSAppleEventsUsageDescription</key>
  <string>NotiHeader 需要自动化权限，以便在你点击刘海提醒时定位到对应的 iTerm2 或终端标签页。</string>
  <key>NSAccessibilityUsageDescription</key>
  <string>NotiHeader 需要辅助功能权限，以便在你点击刘海提醒时自动切换到 Antigravity、千问、豆包工作等客户端的对应会话。</string>
</dict>
</plist>
EOF

if [[ "$SPARKLE_ENABLED" == 1 ]]; then
  plist="$APP_BUNDLE/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Add :SUFeedURL string $feed" "$plist"
  if [[ "$SIGN_MODE" == local-sparkle ]]; then
    /usr/libexec/PlistBuddy -c "Add :NotiHeaderLocalUpdateSigningFingerprint string $pinned" "$plist"
  fi
  /usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string $key" "$plist"
  for truth_key in SURequireSignedFeed SUVerifyUpdateBeforeExtraction SURequireFeedBundleIdentifier; do
    /usr/libexec/PlistBuddy -c "Add :$truth_key bool true" "$plist"
  done
  for false_key in SUAllowsPackageUpdates SUAllowsKeyRotationBeforeExtraction SUEnableAutomaticChecks SUAllowsAutomaticUpdates; do
    /usr/libexec/PlistBuddy -c "Add :$false_key bool false" "$plist"
  done
  mkdir -p "$APP_BUNDLE/Contents/Frameworks"
  /usr/bin/ditto "$SPARKLE_DIR/Sparkle.framework" "$APP_BUNDLE/Contents/Frameworks/Sparkle.framework"
fi

# A signing failure is fatal. Local material stays in the dedicated publisher
# helper; never change other keychains, TCC or identity, or retry interactively.
SIGN_MODE="${NOTIHEADER_SIGNING_MODE:-adhoc}"
SIGN_FLAGS=(--force)
case "$SIGN_MODE" in
  adhoc)
    if [[ -n "${SIGN_IDENTITY:-}" ]]; then
      echo "Specify signing mode existing or developer-id when setting SIGN_IDENTITY." >&2
      exit 2
    fi
    SIGN_IDENTITY=-
    echo "==> Local ad-hoc build only; not a trusted release or a persistent permission identity."
    ;;
  existing)
    : "${SIGN_IDENTITY:?Specify an already available signing identity.}"
    if [[ "$SIGN_IDENTITY" == "-" ]]; then exit 2; fi
    SIGN_FLAGS+=(--timestamp=none)
    ;;
  local-sparkle)
    [[ "$SPARKLE_ENABLED" == 1 ]] || { echo "Local Sparkle mode requires NOTIHEADER_ENABLE_SPARKLE=1." >&2; exit 2; }
    "$ROOT_DIR/scripts/prepare-local-signing.sh" --require-unlocked
    SIGN_FLAGS+=(--timestamp=none)
    ;;
  developer-id)
    : "${SIGN_IDENTITY:?Specify an already available Developer ID Application identity.}"
    if [[ "$SIGN_IDENTITY" == "-" ]]; then exit 2; fi
    SIGN_FLAGS+=(--options runtime --timestamp)
    ;;
  *)
    echo "Unknown NOTIHEADER_SIGNING_MODE." >&2
    exit 2
    ;;
esac
if [[ -n "${SIGN_KEYCHAIN:-}" ]]; then SIGN_FLAGS+=(--keychain "$SIGN_KEYCHAIN"); fi
if [[ "$SPARKLE_ENABLED" == 1 ]]; then
  framework="$APP_BUNDLE/Contents/Frameworks/Sparkle.framework"
  while IFS= read -r -d '' component; do
    /usr/bin/codesign "${SIGN_FLAGS[@]}" --preserve-metadata=identifier,entitlements --sign "$SIGN_IDENTITY" "$component"
  done < <(/usr/bin/find "$framework/Versions" -depth \( -type d \( -name '*.app' -o -name '*.xpc' \) -o -type f -name 'Autoupdate' \) -print0)
  /usr/bin/codesign "${SIGN_FLAGS[@]}" --sign "$SIGN_IDENTITY" "$framework"
fi
if [[ "$SIGN_MODE" == local-sparkle ]]; then
  app_req="identifier \"io.notiheader.app\" and certificate leaf = H\"$pinned\""
  helper_req="identifier \"io.notiheader.app.nh\" and certificate leaf = H\"$pinned\""
  /usr/bin/codesign "${SIGN_FLAGS[@]}" --sign "$SIGN_IDENTITY" --identifier io.notiheader.app.nh -r "=designated => $helper_req" "$APP_BUNDLE/Contents/MacOS/nh"
  /usr/bin/codesign "${SIGN_FLAGS[@]}" --sign "$SIGN_IDENTITY" -r "=designated => $app_req" "$APP_BUNDLE"
  /usr/bin/codesign --verify --strict -R="$helper_req" "$APP_BUNDLE/Contents/MacOS/nh"
  /usr/bin/codesign --verify --strict -R="$app_req" "$APP_BUNDLE"
else
  /usr/bin/codesign "${SIGN_FLAGS[@]}" --sign "$SIGN_IDENTITY" --identifier io.notiheader.app.nh "$APP_BUNDLE/Contents/MacOS/nh"
  /usr/bin/codesign "${SIGN_FLAGS[@]}" --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
fi
/usr/bin/python3 "$ROOT_DIR/scripts/verify-universal-app.py" "$APP_BUNDLE"
if [[ "$SIGN_MODE" == developer-id ]]; then
  for bin in "$APP_BUNDLE" "$APP_BUNDLE/Contents/MacOS/nh"; do
    signature=$(/usr/bin/codesign -dv --verbose=4 "$bin" 2>&1)
    grep -q '^Authority=Developer ID Application:' <<< "$signature"
  done
fi
if is_running_at_destination; then
  echo "NotiHeader started during the build. The installed version was not changed." >&2
  exit 2
fi
if [[ -e "$FINAL_BUNDLE" ]]; then
  PREVIOUS_DIR="$(mktemp -d "$OUT_DIR/.notiheader-backup.XXXXXX")"
  mv "$FINAL_BUNDLE" "$PREVIOUS_DIR/${APP_NAME}.app"
  if ! mv "$APP_BUNDLE" "$FINAL_BUNDLE"; then
    mv "$PREVIOUS_DIR/${APP_NAME}.app" "$FINAL_BUNDLE"
    exit 1
  fi
  echo "Previous bundle: $PREVIOUS_DIR/${APP_NAME}.app"
else
  mv "$APP_BUNDLE" "$FINAL_BUNDLE"
fi
echo "Built (not installed or started): $FINAL_BUNDLE"
echo "Developer ID mode does not notarize or create a signed update."
