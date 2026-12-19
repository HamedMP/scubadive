#!/bin/bash
# CI uses a clean simulator. Never capture the screen of an existing device.
set -euo pipefail
app=${1:?Pass the Debug simulator .app path}
test -s "$app/badge.png"
mkdir -p target/previews
# Use an installed phone model and runtime, even when the runner image changes.
read -r model runtime < <(xcrun simctl list devices available -j | python3 -c '
import json, sys
for runtime, phones in reversed(json.load(sys.stdin)["devices"].items()):
    for phone in phones:
        if phone["name"].startswith("iPhone") and "Max" not in phone["name"]:
            print(phone["deviceTypeIdentifier"], runtime)
            sys.exit(0)
sys.exit("No iPhone simulator installed")
')
sim=$(xcrun simctl create "Live Preview $$" "$model" "$runtime")
trap 'xcrun simctl delete "$sim"' EXIT
xcrun simctl boot "$sim"
xcrun simctl bootstatus "$sim" -b >target/sim-boot.log
xcrun simctl install "$sim" "$app"
bundle=dev.scubadive.ios
result="$(xcrun simctl get_app_container "$sim" "$bundle" data)/Documents/scuba-live-result"
xcrun simctl launch "$sim" "$bundle" --scuba-live-test
for _ in {1..60}; do
    if [[ -s "$result" ]]; then
        grep -qx PASS "$result" || { echo "Live simulator checks failed"; exit 1; }
        sleep 4
        xcrun simctl io "$sim" screenshot target/previews/iphone-live.png
        swift tests/CheckAvatar.swift target/previews/iphone-live.png
        exit 0
    fi
    sleep 1
done
echo "Timed out waiting for the offline Live checks" >&2
exit 1
