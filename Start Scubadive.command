#!/bin/bash
set -eo pipefail
umask 077
cd "$(dirname "$0")"
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:$PATH"
if [[ ! -x target/release/scubadive || ! -x target/release/ScubadiveBridge ]]; then
    ./mac/build.sh
fi
echo "Scubadive · Private phone microphone"
echo "Open Skydive and keep its launcher visible and muted."
status=target/launcher-status
echo checking > "$status"
while ! target/release/ScubadiveBridge --request-access | tee "$status"; do
    echo "Complete setup above. Press Return to retry or Control-C to quit."
    read -r
done
echo "Press Return for direct WebRTC or type t for Tailscale on both devices."
read -r network
case "$network" in
    "") route=--web; echo "Keep the Mac browser tab open while paired." ;;
    t|T) route=--tailscale; echo "Scan the private QR and confirm the phone digits here." ;;
    *) echo "Unknown network choice. Run the launcher again."; exit 1 ;;
esac
options=()
echo "Share your entire primary screen with your paired phone? [y/N]"
read -r answer
if [[ "$answer" == y || "$answer" == Y ]]; then
    if target/release/ScubadiveScreen --request-access; then
        options+=(--screen)
    else
        echo "Screen Recording is unavailable. Continuing with voice only."
    fi
fi
echo "While live, other apps using your Mac input may hear phone audio."
echo "Press Control-C to end. Screen lock and sleep end sharing."
echo launching > "$status"
/usr/bin/caffeinate -i ./target/release/scubadive skydive "${options[@]}" "$route"
echo finished > "$status"
