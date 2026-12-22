#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $(uname -s) != Darwin || ${1:-} != --paid || -z ${OPENAI_API_KEY:-} ]]; then
    echo "On Mac, set OPENAI_API_KEY and run scripts/eval-live-voice.sh --paid [--priority] [--balanced]" >&2
    exit 2
fi
command -v node >/dev/null
test -x "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
work=$(mktemp -d "${TMPDIR:-/tmp}/scubadive-voice.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
framework=$(./mac/Menu/framework.sh)
cp tests/live-voice.cjs "$work/"
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
    -F "$framework" -import-objc-header "$framework/../ios-arm64/WebRTC.framework/Headers/RTCAudioDevice.h" \
    -Xlinker -rpath -Xlinker "$framework" ios/Scubadive/CanvasVector.swift \
    mac/AudioDevices.swift mac/Menu/{LiveScreenEncoder,LiveBuiltInAudio,CaptionPlacement,LiveRTC,LiveProtocol,LiveDirect,LiveGoogle,LiveCanvas,LiveBrowser,LiveDesktop,ScreenPrivacy,LiveWriting}.swift \
    tests/LiveVoiceEval.swift -o "$work/check"
cd "$work"
./check "$@"
