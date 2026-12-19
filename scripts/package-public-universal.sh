#!/usr/bin/env bash
# Package only the verified, ad-hoc GitHub build; never archive a private update profile.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
app="${1:?usage: package-public-universal.sh NotiHeader.app output-directory}"
out="${2:?specify output directory}"
[[ -d "$app" && ! -L "$app" && "$(basename "$app")" == NotiHeader.app ]]
/usr/bin/python3 "$root/scripts/verify-universal-app.py" "$app" --public
for product in "$app" "$app/Contents/MacOS/nh"; do
  for arch in arm64 x86_64; do
    metadata="$(/usr/bin/codesign --display --architecture "$arch" -vv "$product" 2>&1)"
    grep -Fxq 'Signature=adhoc' <<<"$metadata" || { echo 'Refusing to package a non-public signing identity' >&2; exit 2; }
  done
done
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 2
mkdir -p "$out"
out="$(cd "$out" && pwd)"
zip="$out/NotiHeader-v$version-macos-universal.zip"
[[ ! -e "$zip" ]]
stage="$(mktemp -d "$out/.package.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
/usr/bin/ditto -c -k --norsrc --keepParent "$app" "$stage/package.zip"
/usr/bin/ditto -x -k "$stage/package.zip" "$stage/unzip"
/usr/bin/python3 "$root/scripts/verify-universal-app.py" "$stage/unzip/NotiHeader.app" --public
for product in NotiHeader nh; do
  /usr/bin/cmp "$app/Contents/MacOS/$product" "$stage/unzip/NotiHeader.app/Contents/MacOS/$product"
done
mv "$stage/package.zip" "$zip"
/usr/bin/shasum -a 256 "$zip"
