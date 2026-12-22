#!/bin/bash
# Render the real views in offscreen windows with synthetic state. No desktop capture.
set -euo pipefail
mkdir -p target/previews
framework=$(./mac/Menu/framework.sh)
work=$(mktemp -d "$PWD/target/preview.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
cp mac/Menu/*.swift "$work/"
cp brand/{Pearl.png,Bricolage.ttf,Caustics.png} mac/Menu/Ocean.jpg "$work/"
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
# Keep screen capture, input observation and networking out of the isolated fixture.
sed -i "" -e 's/rtc?.setScreenShared(false) == true/true/' -e 's/rtc?.setScreenShared(true) == true/true/' \
    -e 's/^        observeDesktop()$/        \/\/ No global input observer in preview/' "$work/LiveSession.swift"
sed -i "" 's@let html = try await PublicPage.fetch(url)@let html = "<h1>Lisbon offsite</h1><h2>Travel budget</h2><p>Flights — €1,200</p><p>Accommodation — €1,650</p><p>Local transport — €250</p><h2>Total — €3,100</h2>"@' "$work/LiveBrowser.swift"
grep -q 'let html = "<h1>Lisbon offsite' "$work/LiveBrowser.swift"
cat tests/PreviewRTC.swift >>"$work/LiveRTC.swift"
# Run the real turn scheduler with a recording launcher. The fixture supplies
# the replacement declarations, so a failed rename is a compile error.
sed -i "" -e 's/private func activate(/private func unusedActivate(/' \
    -e 's/private var desktopReady: Bool/private var unusedDesktopReady: Bool/' \
    -e 's/LiveApp.pageBrowser(front: NSWorkspace.shared.frontmostApplication)/LiveApp.pageBrowser(front: .current)/' \
    -e 's/let front = NSWorkspace.shared.frontmostApplication$/let front: NSRunningApplication? = .current/' "$work/LiveSession.swift"
grep -q 'let front: NSRunningApplication? = .current' "$work/LiveSession.swift"
cat tests/BrowserEval.swift >>"$work/LiveSession.swift"
cat tests/PreviewReply.swift >>"$work/LiveSession.swift"
cat tests/PreviewPointer.swift >>"$work/LiveDesktop.swift"
cat tests/MacPreviews.swift >>"$work/LiveHUD.swift"
swiftc -j 5 -swift-version 5 -parse-as-library -target arm64-apple-macosx14.0 \
    -F "$framework" -import-objc-header "$framework/../ios-arm64/WebRTC.framework/Headers/RTCAudioDevice.h" \
    -Xlinker -rpath -Xlinker "$framework" \
    ios/Scubadive/CanvasVector.swift mac/AudioDevices.swift "$work"/*.swift -o "$work/preview"
"$work/preview" -live.quietReplies YES
"$work/preview" --assistant
