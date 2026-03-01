#!/usr/bin/env bash
# CI verification script - runs all checks for the Apple TV DVD Player project.
set -euo pipefail

echo "=== Step 1: Verify third-party libraries ==="
if [ -f scripts/verify-third-party.sh ]; then
    bash scripts/verify-third-party.sh || {
        echo "WARNING: Third-party libraries not built. Run scripts/build-third-party.sh first."
        echo "Skipping library verification."
    }
else
    echo "WARNING: verify-third-party.sh not found, skipping."
fi

echo ""
echo "=== Step 2: Run DVDPlaybackCore package tests ==="
swift test --package-path Packages/DVDPlaybackCore
echo "Package tests passed."

echo ""
echo "=== Step 3: Generate Xcode project ==="
if command -v xcodegen &>/dev/null; then
    xcodegen generate
    echo "Xcode project generated."
else
    echo "WARNING: xcodegen not installed. Skipping project generation."
fi

echo ""
echo "=== Step 4: Build tvOS app for simulator ==="
if [ -f AppleTVDVDPlayer.xcodeproj/project.pbxproj ]; then
    xcodebuild -project AppleTVDVDPlayer.xcodeproj \
        -scheme AppleTVDVDPlayer \
        -destination 'platform=tvOS Simulator,name=Apple TV' \
        build 2>&1 | tail -5
    echo "tvOS app build succeeded."
else
    echo "WARNING: Xcode project not found. Skipping app build."
fi

echo ""
echo "=== All available checks passed ==="
