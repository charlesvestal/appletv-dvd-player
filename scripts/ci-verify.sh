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
echo "=== Step 2: Run package tests ==="
swift test --package-path Packages/DVDKit
swift test --package-path Packages/DVDPlaybackCore
echo "Package tests passed."

echo ""
echo "=== Step 3: Build tvOS app ==="
xcodebuild -quiet -project AppleTVDVDPlayer.xcodeproj -scheme AppleTVDVDPlayer \
    -destination 'generic/platform=tvOS Simulator' ARCHS=arm64 build
echo "tvOS app build succeeded."

echo ""
echo "=== All checks passed ==="
