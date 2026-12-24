#!/usr/bin/env bash
# Fast local Dev builder & launcher for NotiHeader.
# Runs side-by-side with the production /Applications/NotiHeader.app using an
# isolated Bundle ID (io.notiheader.app.dev), data directory (NotiHeader-Dev),
# port (47322), and amber DEV badges on menu bar, dashboard, and notch alerts.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="${NOTIHEADER_DEV_OUT_DIR:-$ROOT_DIR/dist-dev}"
APP_NAME="NotiHeader Dev"
APP_BUNDLE="$OUT_DIR/${APP_NAME}.app"
APP_EXEC="$APP_BUNDLE/Contents/MacOS/NotiHeader"
PROD_DATA_DIR="$HOME/Library/Application Support/NotiHeader"
DEV_DATA_DIR="${NOTIHEADER_DATA_DIR:-$HOME/Library/Application Support/NotiHeader-Dev}"

SYNC_DB=0
BUILD_ONLY=0
STOP_ONLY=0

usage() {
  cat <<'EOF'
Usage: ./scripts/dev-app.sh [options]

Options:
  --sync-db     Safely snapshot production usage.sqlite into NotiHeader-Dev before launch
  --build-only  Build dist-dev/NotiHeader Dev.app without launching it
  --stop        Stop only the running NotiHeader Dev instance (leaves production untouched)
  -h, --help    Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --sync-db)    SYNC_DB=1 ;;
    --build-only) BUILD_ONLY=1 ;;
    --stop)       STOP_ONLY=1 ;;
    -h|--help)    usage; exit 0 ;;
    *)            echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

stop_dev_instance() {
  local pids=()
  local pid
  for pid in $(pgrep -x NotiHeader || true); do
    local cmd
    cmd="$(ps -p "$pid" -o comm= 2>/dev/null || true)"
    if [[ "$cmd" == "$APP_EXEC" ]]; then
      pids+=("$pid")
    fi
  done
  if [[ ${#pids[@]} -gt 0 ]]; then
    echo "==> Stopping existing NotiHeader Dev (PID: ${pids[*]})..."
    kill -TERM "${pids[@]}" 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      local alive=0
      for pid in "${pids[@]}"; do
        if kill -0 "$pid" 2>/dev/null; then alive=1; fi
      done
      [[ "$alive" == 0 ]] && break
      sleep 0.2
    done
  fi
}

if [[ "$STOP_ONLY" == 1 ]]; then
  stop_dev_instance
  echo "Stopped NotiHeader Dev (production /Applications/NotiHeader.app untouched)."
  exit 0
fi

if [[ "$SYNC_DB" == 1 ]]; then
  mkdir -m 700 -p "$DEV_DATA_DIR"
  if [[ -f "$PROD_DATA_DIR/usage.sqlite" ]]; then
    echo "==> Creating WAL-safe snapshot of production usage.sqlite -> $DEV_DATA_DIR/usage.sqlite..."
    rm -f "$DEV_DATA_DIR/usage.sqlite" "$DEV_DATA_DIR/usage.sqlite-wal" "$DEV_DATA_DIR/usage.sqlite-shm"
    /usr/bin/sqlite3 "$PROD_DATA_DIR/usage.sqlite" ".backup '$DEV_DATA_DIR/usage.sqlite'"
  else
    echo "==> No production usage.sqlite found at $PROD_DATA_DIR/usage.sqlite; skipping sync."
  fi
fi

cd "$ROOT_DIR"
echo "==> Building Debug products for local Dev..."
swift build -c debug
BIN_DIR="$(swift build -c debug --show-bin-path)"

VERSION="$(sed -n 's/^VERSION="${VERSION:-\([^}]*\)}"$/\1/p' "$ROOT_DIR/scripts/build-app.sh" | head -n 1)"
BUILD_NUMBER="$(sed -n 's/^BUILD_NUMBER="${BUILD_NUMBER:-\([^}]*\)}"$/\1/p' "$ROOT_DIR/scripts/build-app.sh" | head -n 1)"
VERSION="${VERSION:-0.0.0}-dev"
BUILD_NUMBER="${BUILD_NUMBER:-1}"

stop_dev_instance

mkdir -p "$OUT_DIR"
STAGE_DIR="$(mktemp -d "$OUT_DIR/.dev-stage.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT
STAGE_APP="$STAGE_DIR/${APP_NAME}.app"
mkdir -p "$STAGE_APP/Contents/MacOS" "$STAGE_APP/Contents/Resources"

cp -f "$BIN_DIR/NotiHeader" "$STAGE_APP/Contents/MacOS/NotiHeader"
cp -f "$BIN_DIR/nh" "$STAGE_APP/Contents/MacOS/nh"
chmod 755 "$STAGE_APP/Contents/MacOS/NotiHeader" "$STAGE_APP/Contents/MacOS/nh"

if [[ -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
  cp -f "$ROOT_DIR/Resources/AppIcon.icns" "$STAGE_APP/Contents/Resources/AppIcon.icns"
fi
if [[ -d "$ROOT_DIR/Resources/AgentIcons" ]]; then
  cp -R "$ROOT_DIR/Resources/AgentIcons" "$STAGE_APP/Contents/Resources/AgentIcons"
fi

cat > "$STAGE_APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleExecutable</key>
  <string>NotiHeader</string>
  <key>CFBundleIdentifier</key>
  <string>io.notiheader.app.dev</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>NotiHeader Dev</string>
  <key>CFBundleDisplayName</key>
  <string>NotiHeader Dev</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${BUILD_NUMBER}</string>
  <key>NotiHeaderDevMode</key>
  <true/>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
EOF

/usr/bin/codesign --force --sign - --identifier io.notiheader.app.dev.nh "$STAGE_APP/Contents/MacOS/nh"
/usr/bin/codesign --force --sign - "$STAGE_APP"

rm -rf "$APP_BUNDLE"
mv "$STAGE_APP" "$APP_BUNDLE"
echo "==> Built Dev app: $APP_BUNDLE"

if [[ "$BUILD_ONLY" == 0 ]]; then
  echo "==> Launching NotiHeader Dev (data dir: $DEV_DATA_DIR, port: 47322)..."
  open -n "$APP_BUNDLE"
fi
