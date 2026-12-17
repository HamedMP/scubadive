#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p target
xcodebuild -project ios/Scubadive.xcodeproj -scheme Scubadive -configuration Debug -destination 'generic/platform=iOS Simulator' -derivedDataPath "$PWD/target/DerivedData" -quiet build
echo "Built Scubadive for iOS Simulator"
