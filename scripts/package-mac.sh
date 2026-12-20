#!/bin/bash
# Build the native host and package it for local testing on Apple silicon.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $(uname -s) != Darwin || $(uname -m) != arm64 ]]; then
    echo "Packaging requires Apple silicon and macOS 14 or newer." >&2
    exit 1
fi

./mac/Menu/build.sh
out="$PWD/target/package"
archive=Scubadive-macOS-arm64.zip
mkdir -p "$out"
work=$(mktemp -d "$out/build.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
stage="$work/stage"
mkdir "$stage"
ditto --norsrc target/release/Scubadive.app "$stage/Scubadive.app"
cp LICENSE THIRD_PARTY.md scripts/qr-license.txt "$stage/"
ditto --norsrc notices "$stage/notices"
extra=()
if [[ ${SCUBADIVE_IPHONE:-0} == 1 ]]; then
    extra=(ScubadivePhone)
    ditto --norsrc mac/PhoneControl/notices "$stage/notices/PhoneControl"
fi
framework=$(./mac/Menu/framework.sh)
cp "$framework/../LICENSE" "$stage/notices/WebRTC.txt"
cp target/DerivedData/SourcePackages/checkouts/webrtc/LICENSE.md "$stage/notices/WebRTC-package.md"
rust_docs="$(rustc --print sysroot)/share/doc/rust"
if [[ -f "$rust_docs/COPYRIGHT-library.html" && -d "$rust_docs/licenses" ]]; then
    mkdir -p "$stage/notices/rust-stdlib"
    cp "$rust_docs/COPYRIGHT-library.html" "$stage/notices/rust-stdlib/"
    ditto --norsrc "$rust_docs/licenses" "$stage/notices/rust-stdlib/licenses"
fi

if [[ -n ${CLERK_PUBLISHABLE_KEY:-} ]]; then
    for dependency in clerk-ios Nuke PhoneNumberKit; do
        cp "target/mac-account/checkouts/$dependency/LICENSE" "$stage/notices/$dependency.txt"
    done
fi

# Archive only the staged application and notices, never the build tree.
# Verify the extracted payload so packaging errors also fail the build.
ditto -c -k --norsrc "$stage" "$work/$archive"
ditto -x -k "$work/$archive" "$work/check"
app="$work/check/Scubadive.app"
codesign --verify --deep --strict "$app"
cmp web/shots/badge.png "$app/Contents/Resources/LiveMask.png"
for tool in ScubadiveMenu scubadive ScubadiveBridge ScubadiveScreen ${extra[@]+"${extra[@]}"}; do
    binary="$app/Contents/MacOS/$tool"
    test -x "$binary"
    test "$(lipo -archs "$binary")" = arm64
    codesign --verify --strict "$binary"
    signature=$(codesign --display --verbose=4 "$binary" 2>&1)
    grep -Eq '^Signature=adhoc|flags=.*\(adhoc([,)]|$)' <<< "$signature"
done

# Reject stale artifacts, drivers, packages or other unexpected app files.
(
    cd "$app"
    test "$(find . -type l | wc -l)" -eq 3
    test "$(readlink Contents/Frameworks/WebRTC.framework/Versions/Current)" = A
    test "$(readlink Contents/Frameworks/WebRTC.framework/WebRTC)" = Versions/Current/WebRTC
    test "$(readlink Contents/Frameworks/WebRTC.framework/Resources)" = Versions/Current/Resources
    codesign --verify --strict Contents/Frameworks/WebRTC.framework
    if [[ -n ${CLERK_PUBLISHABLE_KEY:-} ]]; then
        for name in Clerk_ClerkKit Clerk_ClerkKitUI Nuke_Nuke PhoneNumberKit_PhoneNumberKit; do
            diff -r "$OLDPWD/target/mac-account/release/$name.bundle" "Contents/Resources/$name.bundle"
        done
        find . -type f | grep -Ev '^\./Contents/Resources/(Clerk_ClerkKit(UI)?|Nuke_Nuke|PhoneNumberKit_PhoneNumberKit)\.bundle/' | LC_ALL=C sort
    else
        find . -type f | LC_ALL=C sort
    fi
) > "$work/files"
cat > "$work/expected" <<'LIST'
./Contents/Frameworks/WebRTC.framework/Versions/A/Resources/Info.plist
./Contents/Frameworks/WebRTC.framework/Versions/A/Resources/PrivacyInfo.xcprivacy
./Contents/Frameworks/WebRTC.framework/Versions/A/WebRTC
./Contents/Frameworks/WebRTC.framework/Versions/A/_CodeSignature/CodeResources
./Contents/Info.plist
./Contents/MacOS/ScubadiveBridge
./Contents/MacOS/ScubadiveMenu
./Contents/MacOS/ScubadiveScreen
./Contents/MacOS/scubadive
./Contents/Resources/Bricolage.ttf
./Contents/Resources/Caustics.png
./Contents/Resources/OFL.txt
./Contents/Resources/Pearl.png
./Contents/Resources/LiveMask.png
./Contents/Resources/Ocean.jpg
./Contents/Resources/Scubadive.icns
./Contents/_CodeSignature/CodeResources
LIST
if [[ ${SCUBADIVE_IPHONE:-0} == 1 ]]; then echo './Contents/MacOS/ScubadivePhone' >> "$work/expected"; fi
LC_ALL=C sort "$work/expected" | diff -u - "$work/files"
for file in LICENSE THIRD_PARTY.md qr-license.txt; do
    cmp "$stage/$file" "$work/check/$file"
done
diff -r "$stage/notices" "$work/check/notices"

mv "$work/$archive" "$out/"
cd "$out"
shasum -a 256 "$archive" > "$archive.sha256"
shasum -a 256 -c "$archive.sha256"
