#!/bin/bash
# Initial, non-upgrading feed for this local signing profile only. Never replaces a feed.
set -eu
umask 077
root="$(cd "$(dirname "$0")/.." && pwd)"
app=${1:?Verify and seed a baseline .app}
archive=${2:?Pinned official Sparkle archive}
profile="$HOME/Library/Application Support/NotiHeaderLocalUpdateV2"
feed="$profile/feed"
check(){ [[ ! -L "$1" && "$(/usr/bin/stat -f '%u:%Lp' "$1")" == "$(/usr/bin/id -u):$2" ]]; }
check "$profile" 700; check "$feed" 700; check "$profile/sparkle-secret" 600; check "$profile/certificate.sha1" 600
[[ -z "$(/usr/bin/find "$feed" -mindepth 1 -maxdepth 1 -print -quit)" ]] || { echo 'Channel already initialized, refusing to overwrite.' >&2; exit 2; }
pin="$(cat "$profile/certificate.sha1")"; [[ "$pin" =~ ^[0-9A-F]{40}$ ]]
field(){ /usr/libexec/PlistBuddy -c "Print :$1" "$app/Contents/Info.plist"; }
/usr/bin/codesign --verify --deep --strict -R="identifier \"io.notiheader.app\" and certificate leaf = H\"$pin\"" "$app"
/usr/bin/codesign --verify --strict -R="identifier \"io.notiheader.app.nh\" and certificate leaf = H\"$pin\"" "$app/Contents/MacOS/nh"
[[ "$(field NotiHeaderLocalUpdateSigningFingerprint)" == "$pin" && "$(field SUPublicEDKey)" == "$(cat "$profile/sparkle-public.txt")" && "$(field SUFeedURL)" == http://localhost:18745/appcast.xml ]]
for k in SURequireSignedFeed SUVerifyUpdateBeforeExtraction SURequireFeedBundleIdentifier; do [[ "$(field "$k")" == true ]]; done
for k in SUAllowsPackageUpdates SUAllowsKeyRotationBeforeExtraction SUEnableAutomaticChecks SUAllowsAutomaticUpdates; do [[ "$(field "$k")" == false ]]; done
n="$(field CFBundleVersion)"; [[ "$n" =~ ^[1-9][0-9]{0,8}$ ]]
t="$(mktemp -d "$profile/.seed.XXXXXXXX")"; trap 'rm -rf "$t"' EXIT
s="$("$root/scripts/prepare-sparkle.sh" "$t/tools" "$archive")"
mkdir -m 700 "$t/feed"
z="NotiHeader-build-$n.zip"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$app" "$t/feed/$z"
"$s/bin/generate_appcast" --ed-key-file "$profile/sparkle-secret" --download-url-prefix http://localhost:18745/ --maximum-deltas 0 "$t/feed"
"$s/bin/sign_update" --ed-key-file "$profile/sparkle-secret" --verify "$t/feed/appcast.xml"
signature="$(/usr/bin/python3 - "$t/feed/appcast.xml" "$z" "$n" <<'PY'
import sys,xml.etree.ElementTree as ET
d=ET.parse(sys.argv[1]); x='{http://www.andymatuschak.org/xml-namespaces/sparkle}'; c=d.find('channel'); items=c.findall('item')
assert c.findtext(x+'bundleIdentifier')=='io.notiheader.app' and len(items)==1
e=items[0].find('enclosure'); assert items[0].findtext(x+'version')==sys.argv[3] and e.attrib['url']=='http://localhost:18745/'+sys.argv[2]; print(e.attrib[x+'edSignature'])
PY
)"
"$s/bin/sign_update" --ed-key-file "$profile/sparkle-secret" --verify "$t/feed/$z" "$signature"
chmod 600 "$t/feed/$z" "$t/feed/appcast.xml"
[[ ! -e "$feed/$z" && ! -e "$feed/appcast.xml" ]]
/bin/ln "$t/feed/$z" "$feed/$z"; /bin/ln "$t/feed/appcast.xml" "$feed/appcast.xml"
echo "Signed baseline feed $n initialized; no newer update offered."
