#!/usr/bin/env bash
# Archives the app and uploads it to TestFlight.
#   tools/deploy-testflight.sh [--archive-only]
#
# Needs an App Store Connect key with the Admin role, named in .deploy.local:
#   ASC_KEY_ID=...
#   ASC_ISSUER_ID=...
# with the key itself in ~/.appstoreconnect/private_keys/AuthKey_<id>.p8.
# The build number is the number of commits, so commit before each upload.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -f .deploy.local ] && source .deploy.local
: "${ASC_KEY_ID:?set it in .deploy.local}" "${ASC_ISSUER_ID:?set it in .deploy.local}"

OUT="$PWD/build/testflight"
ARCHIVE="$OUT/DVDPlayer.xcarchive"
KEY=(-allowProvisioningUpdates
    -authenticationKeyPath "${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8}"
    -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
mkdir -p "$OUT"

echo "Archiving..."
rm -rf "$ARCHIVE"
xcodebuild -quiet archive -project AppleTVDVDPlayer.xcodeproj -scheme AppleTVDVDPlayer \
    -configuration Release -destination 'generic/platform=tvOS' \
    -archivePath "$ARCHIVE" -derivedDataPath "$OUT/DerivedData" \
    CURRENT_PROJECT_VERSION="$(git rev-list --count HEAD)" "${KEY[@]}"
echo "Archived $ARCHIVE"
[ "${1:-}" = "--archive-only" ] && exit 0

cat > "$OUT/options.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>method</key><string>app-store-connect</string>
    <key>destination</key><string>upload</string>
    <key>signingStyle</key><string>automatic</string>
    <key>uploadSymbols</key><true/>
</dict></plist>
PLIST

echo "Uploading..."
# Xcode needs the rsync from macOS, not the one from Homebrew.
PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH" xcodebuild -exportArchive -archivePath "$ARCHIVE" \
    -exportOptionsPlist "$OUT/options.plist" -exportPath "$OUT" "${KEY[@]}"
echo "Uploaded. TestFlight needs 5 to 15 minutes to process it."
