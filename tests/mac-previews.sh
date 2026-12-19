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
cat >>"$work/LiveSession.swift" <<'SWIFT'

extension LiveSession {
    func previewReply() {
        phase = .talking
        textMode = false
        readMode = true
        quietReplies = true
        status = "Listening"
        spoken = "I circled the fish on your screen."
    }
}
SWIFT
cat tests/MacPreviews.swift >>"$work/LiveHUD.swift"
swiftc -swift-version 5 -parse-as-library -target arm64-apple-macosx14.0 \
    -F "$framework" -Xlinker -rpath -Xlinker "$framework" \
    ios/Scubadive/CanvasVector.swift mac/AudioDevices.swift "$work"/*.swift -o "$work/preview"
"$work/preview" -live.quietReplies YES
