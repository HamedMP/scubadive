#!/bin/sh
set -eu
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:$PATH"
cd "$(dirname "$0")/.."
cargo build --locked --release
if [ ! -x target/release/ScubadiveBridge ] || [ mac/Bridge.swift -nt target/release/ScubadiveBridge ] ||
    [ mac/AudioDevices.swift -nt target/release/ScubadiveBridge ]; then
    swiftc -O -parse-as-library mac/AudioDevices.swift mac/Bridge.swift -o target/release/ScubadiveBridge
fi
target/release/ScubadiveBridge --test-audio-devices
if [ ! -x target/release/ScubadiveScreen ] || [ mac/Screen.swift -nt target/release/ScubadiveScreen ] || [ mac/Menu/ScreenPrivacy.swift -nt target/release/ScubadiveScreen ]; then
    swiftc -O -parse-as-library -target "$(uname -m)-apple-macosx14.0" mac/Screen.swift mac/Menu/ScreenPrivacy.swift -o target/release/ScubadiveScreen
fi
echo "Built target/release/scubadive and the adjacent Mac helper."
