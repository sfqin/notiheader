#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="NotiHeader"
VERSION="${VERSION:-0.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
if [ -z "${GITHUB_REPO:-}" ]; then
  ORIGIN_URL="$(git -C "$ROOT_DIR" remote get-url origin 2>/dev/null || true)"
  if [[ "$ORIGIN_URL" =~ github\.com[:/]([^/]+/[^/.]+)(\.git)?$ ]]; then
    GITHUB_REPO="${BASH_REMATCH[1]}"
  else
    GITHUB_REPO=""
  fi
fi
OUT_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$OUT_DIR/${APP_NAME}.app"

echo "==> Building release binaries (NotiHeader + nh)..."
cd "$ROOT_DIR"
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
echo "==> Binaries in: $BIN_DIR"

# Update the bundle in-place so the .app directory inode stays stable for macOS LaunchServices / TCC.
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp -f "$BIN_DIR/NotiHeader" "$APP_BUNDLE/Contents/MacOS/NotiHeader"
cp -f "$BIN_DIR/nh" "$APP_BUNDLE/Contents/MacOS/nh"
chmod +x "$APP_BUNDLE/Contents/MacOS/NotiHeader" "$APP_BUNDLE/Contents/MacOS/nh"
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

# Use a persistent local self-signed code-signing identity so the Designated Requirement binds
# to the certificate leaf hash (identifier + cert leaf) instead of a per-build ad-hoc cdhash.
# This prevents macOS TCC Accessibility ("设备控制和数据访问") from breaking on every rebuild.
sign_bundle() {
  if [ -n "${SIGN_IDENTITY:-}" ]; then
    echo "==> Signing $APP_BUNDLE with identity: $SIGN_IDENTITY..."
    codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
    return
  fi

  if [ -z "${CI:-}" ] && command -v openssl >/dev/null 2>&1 && command -v security >/dev/null 2>&1; then
    local SUPPORT_DIR="$HOME/Library/Application Support/NotiHeader"
    local KC_PATH="$SUPPORT_DIR/local-signing.keychain-db"
    local CERT_NAME="NotiHeader Local Dev"
    local KC_SERVICE="io.notiheader.local-signing"
    local KC_PASS=""
    mkdir -p "$SUPPORT_DIR"

    # Retrieve per-machine random keychain password from the user's login keychain.
    KC_PASS="$(security find-generic-password -s "$KC_SERVICE" -a "$USER" -w 2>/dev/null || true)"

    # If an old keychain exists without a stored login-keychain secret, recreate it with a random password.
    if [ -f "$KC_PATH" ] && [ -z "$KC_PASS" ]; then
      echo "==> Rotating legacy local signing keychain to a random per-machine password..."
      rm -f "$KC_PATH"
      # Clear stale TCC entry bound to the old certificate leaf hash so re-authorization works cleanly.
      tccutil reset Accessibility io.notiheader.app >/dev/null 2>&1 || true
    fi

    if [ ! -f "$KC_PATH" ]; then
      echo "==> Creating persistent local code-signing identity ($CERT_NAME)..."
      if [ -z "$KC_PASS" ]; then
        KC_PASS="$(openssl rand -hex 32)"
        security add-generic-password -U -s "$KC_SERVICE" -a "$USER" -w "$KC_PASS" >/dev/null
      fi
      local TMP_SIGN
      TMP_SIGN="$(umask 077 && mktemp -d)"
      cat > "$TMP_SIGN/cert.cfg" <<'CERTCFG'
[ req ]
default_bits       = 2048
distinguished_name = req_dn
x509_extensions    = codesign_ext
prompt             = no

[ req_dn ]
CN = NotiHeader Local Dev

[ codesign_ext ]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CERTCFG
      (
        umask 077
        openssl req -x509 -newkey rsa:2048 -nodes \
          -keyout "$TMP_SIGN/key.pem" -out "$TMP_SIGN/cert.pem" \
          -days 3650 -config "$TMP_SIGN/cert.cfg" 2>/dev/null
        openssl pkcs12 -export -legacy \
          -out "$TMP_SIGN/id.p12" -inkey "$TMP_SIGN/key.pem" -in "$TMP_SIGN/cert.pem" \
          -passout "pass:$KC_PASS" 2>/dev/null || \
        openssl pkcs12 -export \
          -out "$TMP_SIGN/id.p12" -inkey "$TMP_SIGN/key.pem" -in "$TMP_SIGN/cert.pem" \
          -passout "pass:$KC_PASS" 2>/dev/null
      )
      security create-keychain -p "$KC_PASS" "$KC_PATH"
      security set-keychain-settings "$KC_PATH"
      security unlock-keychain -p "$KC_PASS" "$KC_PATH"
      security import "$TMP_SIGN/id.p12" -k "$KC_PATH" -P "$KC_PASS" -T /usr/bin/codesign >/dev/null
      security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KC_PASS" "$KC_PATH" >/dev/null
      chmod 600 "$KC_PATH"
      rm -rf "$TMP_SIGN"
    fi

    if [ -n "$KC_PASS" ] && security unlock-keychain -p "$KC_PASS" "$KC_PATH" 2>/dev/null; then
      echo "==> Signing $APP_BUNDLE with persistent local identity ($CERT_NAME)..."
      if codesign --force --deep --keychain "$KC_PATH" --sign "$CERT_NAME" "$APP_BUNDLE"; then
        return
      fi
    fi
  fi

  echo "==> Ad-hoc signing $APP_BUNDLE..."
  codesign --force --deep --sign - "$APP_BUNDLE"
}

sign_bundle

# Refresh LaunchServices registration so System Settings sees the updated bundle & icon immediately.
LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [ -x "$LSREG" ]; then
  "$LSREG" -f "$APP_BUNDLE" >/dev/null 2>&1 || true
fi

echo ""
echo "✅ 打包完成: $APP_BUNDLE"
echo "   运行: open \"$APP_BUNDLE\""
echo "   CLI:  \"$APP_BUNDLE/Contents/MacOS/nh\" --help"
echo "   可选: ln -sf \"\$HOME/Library/Application Support/NotiHeader/bin/nh\" /usr/local/bin/nh"
