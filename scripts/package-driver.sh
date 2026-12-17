#!/bin/bash
# Local packaging only. Never installs the driver, restarts audio or uploads artifacts.
set -euo pipefail
cd "$(dirname "$0")/.."
app=${1:?Pass Developer ID Application fingerprint}
installer=${2:?Pass Developer ID Installer fingerprint}
check_identity() {
    [[ $1 =~ ^[0-9A-Fa-f]{40}$ ]] &&
        security find-identity -v | awk -v kind="Developer ID $2: " 'index($0,kind) {print $2}' | grep -Fixq "$1"
}
check_identity "$app" Application
check_identity "$installer" Installer
out="$PWD/target/package"
mkdir -p "$out"
work=$(mktemp -d "$out/mic.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
./mac/Driver/build.sh
driver=Scubadive.driver
mkdir "$work/root"
ditto --norsrc "target/release/$driver" "$work/root/$driver"
test -z "$(find "$work/root" -type l -print)"
codesign --force --options runtime --timestamp --sign "$app" "$work/root/$driver"
verify_driver() {
    codesign --verify --strict --all-architectures -R="anchor apple generic and certificate leaf = H\"$app\"" "$1"
    codesign --display --verbose=4 "$1" 2>&1 | grep '^Timestamp='
    target/release/ScubadiveDriverTest "$1"
}
verify_driver "$work/root/$driver"
pkg=Scubadive-Mic.pkg
location=/Library/Audio/Plug-Ins/HAL
# A root payload with relocation disabled always targets the system HAL folder.
echo '<plist version="1.0"><array/></plist>' > "$work/components.plist"
pkgbuild --root "$work/root" --component-plist "$work/components.plist" \
    --identifier dev.scubadive.mic.driver --version 1 --ownership recommended \
    --install-location "$location" --sign "$installer" --timestamp "$work/$pkg"
pkgutil --check-signature "$work/$pkg" > "$work/signature"
grep -q 'Developer ID Installer:' "$work/signature"
pkgutil --expand-full "$work/$pkg" "$work/check"
grep -Fq "install-location=\"$location\"" "$work/check/PackageInfo"
(
    cd "$work/check/Payload"
    test -z "$(find . -type l -print)"
    find . -type f | LC_ALL=C sort
) > "$work/files"
diff -u - "$work/files" <<'LIST'
./Scubadive.driver/Contents/Info.plist
./Scubadive.driver/Contents/MacOS/Scubadive
./Scubadive.driver/Contents/_CodeSignature/CodeResources
LIST
verify_driver "$work/check/Payload/$driver"
mv "$work/$pkg" "$out/"
echo "Verified local installer at $out/$pkg. Not notarized."
