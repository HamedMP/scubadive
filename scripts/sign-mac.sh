#!/bin/bash
# Local use only. No credentials in CI and no upload to Apple's notary service.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:$PATH"
identity=${1:-}
if [[ ! $identity =~ ^[0-9A-Fa-f]{40}$ ]] ||
   ! security find-identity -v -p codesigning | awk '/"Developer ID Application: / {print $2}' | grep -Fix "$identity" >/dev/null; then
    echo "Pass the SHA-1 fingerprint of a valid Developer ID Application identity." >&2
    exit 1
fi

# Build from the current checkout and verify the file allowlist before signing.
./scripts/package-mac.sh
out="$PWD/target/package"
work=$(mktemp -d "$out/sign.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
stage="$work/stage"
archive=Scubadive-macOS-arm64-DeveloperID.zip
ditto -x -k "$out/Scubadive-macOS-arm64.zip" "$stage"
app="$stage/Scubadive.app"
bundle=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist")
test "$bundle" = dev.scubadive.menu

extra=()
if [[ ${SCUBADIVE_IPHONE:-0} == 1 ]]; then extra=(ScubadivePhone); fi
# Sign the standalone helpers first, then seal the outer bundle and main binary.
for tool in scubadive ScubadiveBridge ScubadiveScreen ${extra[@]+"${extra[@]}"}; do
    codesign --force --options runtime --timestamp --sign "$identity" \
        --identifier "$bundle.$tool" "$app/Contents/MacOS/$tool"
done
rtc="$app/Contents/Frameworks/WebRTC.framework"
codesign --force --options runtime --timestamp --sign "$identity" "$rtc"
# A hardened app cannot load a framework signed by another team.
codesign --verify --strict "$rtc"
otool -l "$app/Contents/MacOS/ScubadiveMenu" | grep 'path @executable_path/../Frameworks ' >/dev/null
codesign --force --options runtime --timestamp --entitlements mac/Menu/Live.entitlements --sign "$identity" "$app"
ditto -c -k --norsrc "$stage" "$work/$archive"
ditto -x -k "$work/$archive" "$work/verify"
app="$work/verify/Scubadive.app"
codesign --verify --deep --strict --all-architectures "$app"
team() { codesign -dv --verbose=4 "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p'; }
test -n "$(team "$app")"
test "$(team "$app")" = "$(team "$app/Contents/Frameworks/WebRTC.framework")"
for tool in ScubadiveMenu scubadive ScubadiveBridge ScubadiveScreen ${extra[@]+"${extra[@]}"}; do
    binary="$app/Contents/MacOS/$tool"
    codesign --verify --strict -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$binary"
    detail=$(codesign --display --verbose=4 "$binary" 2>&1)
    grep -q '^Timestamp=' <<< "$detail"
    grep -Eq 'flags=.*\(.*runtime.*\)' <<< "$detail"
    codesign --display --extract-certificates="$work/cert" "$binary" 2>/dev/null
    test "$(shasum -a 1 "$work/cert0" | awk '{ print toupper($1) }')" = "$(tr '[:lower:]' '[:upper:]' <<< "$identity")"
    echo "$tool verified with Developer ID, hardened runtime and timestamp"
done
mv "$work/$archive" "$out/"
cd "$out"
shasum -a 256 "$archive" > "$archive.sha256"
shasum -a 256 -c "$archive.sha256"
echo "Local signed build only. Notarization and Gatekeeper checks are still required."

# Give Xcode Organizer an archive it can send for notarization using the
# account already signed in on this Mac. Keep each submission separate.
localdir=$(mktemp -d "$out/developer-id.XXXXXXXX")
cd "$localdir"
mkdir -p Scubadive.xcarchive/Products/Applications
ditto "$app" Scubadive.xcarchive/Products/Applications/Scubadive.app
python3 - <<'PY'
import plistlib, subprocess, datetime, re
path='Scubadive.xcarchive/Products/Applications/Scubadive.app'
meta=plistlib.load(open(path+'/Contents/Info.plist','rb'))
sig=subprocess.check_output(['codesign','-dv','--verbose=4',path],stderr=subprocess.STDOUT,text=True)
team=re.search(r'^TeamIdentifier=([A-Z0-9]{10})$',sig,re.M)[1]
identity=re.search(r'^Authority=(Developer ID Application: .+)$',sig,re.M)[1]
data={k:meta[k] for k in ('CFBundleIdentifier','CFBundleShortVersionString','CFBundleVersion')}
data.update(ApplicationPath='Applications/Scubadive.app',Architectures=['arm64'],SigningIdentity=identity,Team=team)
plistlib.dump(dict(ArchiveVersion=2,CreationDate=datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None),Name='Scubadive',SchemeName='Scubadive',ApplicationProperties=data),open('Scubadive.xcarchive/Info.plist','wb'))
plistlib.dump(dict(method='developer-id',destination='upload',teamID=team,signingStyle='manual',signingCertificate='Developer ID Application',uploadSymbols=False),open('options.plist','wb'))
print('Mac Developer ID archive prepared')
PY
echo "Archive and Developer ID export settings in $localdir"
