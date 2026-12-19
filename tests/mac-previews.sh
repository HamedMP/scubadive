#!/bin/bash
# Render the real views in offscreen windows with synthetic state. No desktop capture.
set -euo pipefail
mkdir -p target/previews
framework=$(./mac/Menu/framework.sh)
work=$(mktemp -d "$PWD/target/preview.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
cp mac/Menu/*.swift "$work/"
cp mac/Menu/Ocean.jpg "$work/"
cp web/shots/badge.png "$work/LiveMask.png"
# Compile fixtures beside the file-private members they exercise.
sed 's/^@main @MainActor$/@MainActor/' mac/Menu/Menu.swift >"$work/Menu.swift"
# Only the disposable build has a mock store, a sample history and a
# selectable starting settings tab. Fail if a fixture hook stops matching.
sed -e 's/private struct HomeView/struct HomeView/' \
    -e 's/let access = LiveAccess {/let access = LiveAccess(store: PreviewKeyStore.self) {/' \
    mac/Menu/ScubadiveHome.swift >"$work/ScubadiveHome.swift"
grep -q 'store: PreviewKeyStore.self' "$work/ScubadiveHome.swift"
sed 's/static let shared = LiveHistory()/static let shared = sample()/' \
    mac/Menu/LiveHistory.swift >"$work/LiveHistory.swift"
grep -q 'static let shared = sample()' "$work/LiveHistory.swift"
sed 's/private var tab = Tab.live/private var tab = MacPreviews.assistant ? Tab.assistant : Tab.live/' \
    mac/Menu/LiveSettings.swift >"$work/LiveSettings.swift"
grep -q 'var tab = MacPreviews.assistant' "$work/LiveSettings.swift"
cat tests/PreviewHistory.swift >>"$work/LiveHistory.swift"
cat tests/PreviewReply.swift >>"$work/LiveSession.swift"
cat tests/PreviewPointer.swift >>"$work/LiveDesktop.swift"
cat tests/MacPreviews.swift >>"$work/LiveHUD.swift"
swiftc -swift-version 5 -parse-as-library -target arm64-apple-macosx14.0 \
    -F "$framework" -Xlinker -rpath -Xlinker "$framework" \
    ios/Scubadive/CanvasVector.swift mac/AudioDevices.swift "$work"/*.swift -o "$work/preview"
"$work/preview" -live.quietReplies YES
"$work/preview" --assistant
