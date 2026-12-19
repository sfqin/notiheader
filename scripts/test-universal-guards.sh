#!/usr/bin/env bash
# Deliberately invalid unsigned/executable fixtures only; does not run them.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
w="$(mktemp -d)"
trap 'rm -rf "$w"' EXIT
app="$w/NotiHeader.app"
mkdir -p "$app/Contents/MacOS"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.notiheader.app</string>
<key>CFBundlePackageType</key><string>APPL</string><key>CFBundleExecutable</key><string>NotiHeader</string>
<key>CFBundleVersion</key><string>1</string><key>CFBundleShortVersionString</key><string>0.0.1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string></dict></plist>
PLIST
printf 'int main(void){return 0;}\n' >"$w/main.c"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
for slice in arm64:14.0 x86_64:14.0 x86_64:15.0; do
  /usr/bin/xcrun clang -target "${slice%:*}-apple-macos${slice#*:}" -isysroot "$sdk" "$w/main.c" -o "$w/$slice"
done
for product in NotiHeader nh; do
  lipo -create "$w/arm64:14.0" "$w/x86_64:14.0" -output "$app/Contents/MacOS/$product"
done
sign() { codesign --force --sign - "$app/Contents/MacOS/nh" && codesign --force --sign - "$app"; }
verify() { /usr/bin/python3 "$root/scripts/verify-universal-app.py" "$app" --public; }
reject() {
  if verify >"$w/result" 2>&1; then echo 'unexpected verification success' >&2; exit 1; fi
  grep -Fq "$1" "$w/result" || { cat "$w/result"; exit 1; }
  echo "PASS reject: $1"
}
sign
verify >/dev/null
echo 'PASS valid dual-architecture fixture'
mkdir -p "$app/Contents/Resources"
printf 'fixture' >"$app/Contents/Resources/unlisted.txt"
sign
reject 'unexpected file in public package'
rm "$app/Contents/Resources/unlisted.txt"
cp "$w/arm64:14.0" "$app/Contents/MacOS/nh"
sign
reject 'expected both native slices'
lipo -create "$w/arm64:14.0" "$w/x86_64:15.0" -output "$app/Contents/MacOS/nh"
sign
reject 'slice requires newer than macOS 14.0'
/usr/libexec/PlistBuddy -c 'Add :SUFeedURL string http://localhost/example' "$app/Contents/Info.plist"
reject 'must not configure a private or unverified update feed'
