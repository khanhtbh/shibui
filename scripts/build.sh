#!/bin/bash
# Build Shibui without opening Xcode.
#   scripts/build.sh            Debug build, then launch it
#   scripts/build.sh test       Run the test suite
#   scripts/build.sh release    Release build into dist/Shibui.app (scripts/package-app.sh)
set -euo pipefail
cd "$(dirname "$0")/.."

xcb() { xcodebuild -project Shibui.xcodeproj -scheme Shibui -destination 'platform=macOS' -derivedDataPath .build/xcode -quiet "$@"; }

case "${1:-debug}" in
    debug)
        xcb -configuration Debug build
        app="$PWD/.build/xcode/Build/Products/Debug/Shibui.app"
        # Start a separate instance so an older running copy cannot hide this build.
        open -na "$app"
        printf 'Launched %s/%s\n' "$PWD" "$app" ;;
    test) xcb test ;;
    release) exec bash scripts/package-app.sh ;;
    *) echo "usage: $0 [debug|test|release]" >&2; exit 2 ;;
esac
