#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
for file in Packages/DVDBridges/FFmpeg.xcframework/Info.plist ThirdParty/include/libavcodec/avcodec.h; do
    if [ ! -f "$file" ]; then
        echo "MISSING: $file"
        exit 1
    fi
done
echo "All third-party libraries present."
