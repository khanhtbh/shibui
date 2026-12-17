#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
xcodebuild -project Shibui.xcodeproj -scheme Shibui -configuration Release \
    -destination 'platform=macOS' -derivedDataPath .build/xcode build
mkdir -p dist
ditto .build/xcode/Build/Products/Release/Shibui.app dist/Shibui.app
codesign --verify --strict dist/Shibui.app
printf 'Built %s/dist/Shibui.app\n' "$PWD"
