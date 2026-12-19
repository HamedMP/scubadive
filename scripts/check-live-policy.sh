#!/bin/bash
# Offline. No API connection, user settings, keychain, display capture or input.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/scubadive-policy.XXXXXXXX")
trap 'rm -f "$work/check"; rmdir "$work"' EXIT
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
    ios/Scubadive/CanvasVector.swift mac/Menu/{LiveProtocol,LiveDirect,LiveGoogle,LiveCanvas,LiveBrowser,LiveDesktop,ScreenPrivacy,LiveWriting,PhoneLive}.swift \
    tests/LivePolicyCheck.swift -o "$work/check"
"$work/check" "$@"
