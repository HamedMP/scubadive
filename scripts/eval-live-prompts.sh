#!/bin/bash
# Opt-in model regression check. No real desktop access or input dispatch.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $(uname -s) != Darwin || ${1:-} != --paid || -z ${OPENAI_API_KEY:-} ]]; then
    echo "On Mac, set OPENAI_API_KEY and run scripts/eval-live-prompts.sh --paid" >&2
    exit 2
fi
work=$(mktemp -d "${TMPDIR:-/tmp}/scubadive-model.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
    ios/Scubadive/CanvasVector.swift mac/Menu/{LiveProtocol,LiveDirect,LiveGoogle,LiveCanvas,LiveBrowser,LiveDesktop,ScreenPrivacy,LiveWriting}.swift \
    tests/LivePromptEval.swift -o "$work/check"
"$work/check" --paid
