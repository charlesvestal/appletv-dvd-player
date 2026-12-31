#!/usr/bin/env bash
# Builds the app, installs it on an Apple TV and starts it.
#   tools/run-on-apple-tv.sh [device name]     default: "Living Room"
#   tools/run-on-apple-tv.sh --build-only
#
# If .nas.env exists, the app signs in with it, so there is no password to type on the TV:
#   NAS_HOST=nas.local
#   NAS_USER=name
#   NAS_PASSWORD=secret
#   NAS_SHARE=Media               optional
#   NAS_FOLDER=films/DVDs         optional
# The app then keeps the login in its keychain. .nas.env is not in git.
set -euo pipefail
cd "$(dirname "$0")/.."

DEVICE="${1:-Living Room}"
BUNDLE_ID="com.example.dvdplayer.AppleTVDVDPlayer"
BUILD="$PWD/build/apple-tv"

echo "Building..."
# A debug build, because only that reads the login, but with optimized code.
if ! xcodebuild -quiet -project AppleTVDVDPlayer.xcodeproj -scheme AppleTVDVDPlayer \
    -configuration Debug -destination 'generic/platform=tvOS' -derivedDataPath "$BUILD" \
    -allowProvisioningUpdates SWIFT_OPTIMIZATION_LEVEL=-O build > "$PWD/build/apple-tv.log" 2>&1; then
    grep -E 'error:' "$PWD/build/apple-tv.log" | sort -u
    echo "Build failed. See $PWD/build/apple-tv.log"
    exit 1
fi
APP="$BUILD/Build/Products/Debug-appletvos/AppleTVDVDPlayer.app"
echo "Built $APP"
[ "$DEVICE" = "--build-only" ] && exit 0

echo "Installing on $DEVICE..."
xcrun devicectl --quiet device install app --device "$DEVICE" "$APP"

LOGIN='{}'
if [ -f .nas.env ]; then
    LOGIN="$(python3 - <<'PY'
import json
lines = (line.strip() for line in open(".nas.env"))
print(json.dumps(dict(line.split("=", 1) for line in lines if "=" in line and not line.startswith("#"))))
PY
)"
fi
echo "Starting..."
xcrun devicectl --quiet device process launch --terminate-existing --device "$DEVICE" \
    --environment-variables "$LOGIN" "$BUNDLE_ID"
