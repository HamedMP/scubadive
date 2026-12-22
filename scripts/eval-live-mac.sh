#!/bin/bash
# Keep the local pre-install checks and the macOS CI job on the same path.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $(uname -s) != Darwin || $(uname -m) != arm64 ]]; then
    echo "Run the Live eval in a logged-in Apple silicon Mac session." >&2
    exit 2
fi
bash tests/live-latency.sh
mkdir -p target
work=$(mktemp -d "$PWD/target/live-eval.XXXXXXXX")
trap 'rm -rf "$work"' EXIT

run_probe() {
    local name=$1
    shift
    echo "Running $name"
    xcrun swiftc -parse-as-library -swift-version 5 -target arm64-apple-macosx14.0 \
        "$@" "tests/$name.swift" -o "$work/$name"
    "$work/$name"
}

run_probe LiveSmoke mac/AudioDevices.swift ios/Scubadive/CanvasVector.swift \
    mac/Menu/{LiveAudio,LiveDesktop,ScreenPrivacy,LiveWriting,LiveHistory,LiveContext,LiveProtocol,LiveDirect,LiveGoogle,PhoneLive,LiveAccess,LiveCanvas,LiveBrowser,NotchLayout}.swift
run_probe LiveDirectSmoke mac/Menu/LiveDirect.swift
run_probe LiveGoogleSmoke mac/Menu/{LiveGoogle,GoogleSettings}.swift
run_probe LiveContextSmoke mac/Menu/LiveContext.swift
run_probe LiveMemoryStoreSmoke mac/Menu/LiveMemoryStore.swift
./scripts/test-live-routing.sh
./scripts/check-live-policy.sh
./scripts/test-live-input.sh
./tests/mac-previews.sh
