#!/bin/bash
# Stage or explicitly publish a single local update. Does not install/run anything.
set -euo pipefail
umask 077
root="$(cd "$(dirname "$0")/.." && pwd)"
profile="$HOME/Library/Application Support/NotiHeaderLocalUpdateV2"
baseline="${1:?Usage: stage-local-sparkle-update.sh baseline.app candidate.app official-archive staging-directory [--publish]}"
candidate="${2:?Specify a newer signed candidate.}"
archive_input="${3:?Specify the pinned Sparkle archive.}"
out="${4:?Specify a new staging directory.}"
publish="${5:-}"
[[ -z "$publish" || "$publish" == --publish ]] || exit 2
[[ ! -e "$out" ]] || { echo "Staging directory already exists." >&2; exit 2; }
[[ -d "$profile" && ! -L "$profile" && "$(/usr/bin/stat -f '%u:%Lp' "$profile")" == "$(/usr/bin/id -u):700" ]]
[[ -d "$profile/feed" && ! -L "$profile/feed" && "$(/usr/bin/stat -f '%u:%Lp' "$profile/feed")" == "$(/usr/bin/id -u):700" ]]
[[ -f "$profile/sparkle-secret" && ! -L "$profile/sparkle-secret" && "$(/usr/bin/stat -f '%u:%Lp' "$profile/sparkle-secret")" == "$(/usr/bin/id -u):600" ]]
pin="$(cat "$profile/certificate.sha1")"
public_key="$(cat "$profile/sparkle-public.txt")"
expected_feed="http://localhost:18745/appcast.xml"
[[ "$pin" =~ ^[0-9A-F]{40}$ ]]
field() { /usr/libexec/PlistBuddy -c "Print :$1" "$2/Contents/Info.plist"; }
for app in "$baseline" "$candidate"; do
  [[ -d "$app" && ! -L "$app" ]]
  /usr/bin/codesign --verify --deep --strict -R="identifier \"io.notiheader.app\" and certificate leaf = H\"$pin\"" "$app"
  /usr/bin/codesign --verify --strict -R="identifier \"io.notiheader.app.nh\" and certificate leaf = H\"$pin\"" "$app/Contents/MacOS/nh"
  [[ "$(field NotiHeaderLocalUpdateSigningFingerprint "$app")" == "$pin" && "$(field SUPublicEDKey "$app")" == "$public_key" && "$(field SUFeedURL "$app")" == "$expected_feed" ]]
  for policy in SURequireSignedFeed SUVerifyUpdateBeforeExtraction SURequireFeedBundleIdentifier; do [[ "$(field "$policy" "$app")" == true ]]; done
  for policy in SUAllowsPackageUpdates SUAllowsKeyRotationBeforeExtraction SUEnableAutomaticChecks SUAllowsAutomaticUpdates; do [[ "$(field "$policy" "$app")" == false ]]; done
done
for rel in '' '/Contents/MacOS/nh'; do
  old_req="$(/usr/bin/codesign -d -r- "$baseline$rel" 2>&1 | sed -n 's/^designated => //p')"
  new_req="$(/usr/bin/codesign -d -r- "$candidate$rel" 2>&1 | sed -n 's/^designated => //p')"
  [[ -n "$old_req" && "$old_req" == "$new_req" ]] || { echo "Designated requirement changed." >&2; exit 3; }
done
old="$(field CFBundleVersion "$baseline")"
new="$(field CFBundleVersion "$candidate")"
[[ "$old" =~ ^[1-9][0-9]{0,8}$ && "$new" =~ ^[1-9][0-9]{0,8}$ && "$new" -gt "$old" ]] || { echo "Build must increase strictly." >&2; exit 3; }
mkdir -m 700 -p "$out"
work="$(mktemp -d "$out/.stage.XXXXXX")"
trap 'rm -rf "$work"' EXIT
sparkle="$("$root/scripts/prepare-sparkle.sh" "$work/sparkle" "$archive_input")"
mkdir "$work/feed"
zip_name="NotiHeader-build-$new.zip"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$candidate" "$work/feed/$zip_name"
prefix="${expected_feed%/*}/"
"$sparkle/bin/generate_appcast" --ed-key-file "$profile/sparkle-secret" --download-url-prefix "$prefix" --maximum-deltas 0 "$work/feed"
[[ -s "$work/feed/appcast.xml" ]]
"$sparkle/bin/sign_update" --ed-key-file "$profile/sparkle-secret" --verify "$work/feed/appcast.xml"
/usr/bin/python3 - "$work/feed/appcast.xml" "$prefix$zip_name" "$new" "$work/feed/$zip_name" <<'PY'
import pathlib, sys, xml.etree.ElementTree as ET
root = ET.parse(sys.argv[1])
ns = '{http://www.andymatuschak.org/xml-namespaces/sparkle}'
assert root.findtext('./channel/' + ns + 'bundleIdentifier') == 'io.notiheader.app', "Wrong feed owner"
items = root.findall('./channel/item')
assert len(items) == 1, "Expected exactly one local update"
e = items[0].find('enclosure')
v = items[0].findtext(ns + 'version') or e.attrib.get(ns + 'version')
assert v == sys.argv[3] and e.attrib.get('url') == sys.argv[2], "Wrong version or download source"
assert e.attrib.get(ns + 'edSignature') and e.attrib.get('length') == str(pathlib.Path(sys.argv[4]).stat().st_size), "Signature/length missing"
assert items[0].find(ns + 'deltas') is None, "Unexpected delta"
PY
signature="$(/usr/bin/python3 -c 'import sys,xml.etree.ElementTree as T; print(T.parse(sys.argv[1]).find("./channel/item/enclosure").attrib["{http://www.andymatuschak.org/xml-namespaces/sparkle}edSignature"])' "$work/feed/appcast.xml")"
"$sparkle/bin/sign_update" --ed-key-file "$profile/sparkle-secret" --verify "$work/feed/$zip_name" "$signature"
/bin/mv "$work/feed/$zip_name" "$work/feed/appcast.xml" "$out/"
if [[ "$publish" == --publish ]]; then
  [[ ! -e "$profile/feed/$zip_name" && ! -L "$profile/feed/$zip_name" ]]
  # Never publish a lower version after already publishing a higher one.
  for old_zip in "$profile/feed"/NotiHeader-build-*.zip; do
    [[ -e "$old_zip" ]] || continue
    installed_tag="${old_zip##*/NotiHeader-build-}"
    installed_tag="${installed_tag%.zip}"
    [[ "$installed_tag" =~ ^[1-9][0-9]{0,8}$ && "$new" -gt "$installed_tag" ]] || { echo "Channel already has an equal/newer version." >&2; exit 3; }
  done
  stage="$(mktemp -d "$profile/feed/.publish.XXXXXX")"
  trap 'rm -rf "$work" "$stage"' EXIT
  /bin/cp "$out/$zip_name" "$out/appcast.xml" "$stage/"
  /bin/mv "$stage/$zip_name" "$profile/feed/$zip_name"
  /bin/mv "$stage/appcast.xml" "$profile/feed/appcast.xml"
  echo "Published ONLY to the private local filesystem channel."
fi
printf 'Verified feed and archive for build %s in %s\n' "$new" "$out"
