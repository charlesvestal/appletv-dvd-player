#!/usr/bin/env bash
set -euo pipefail
for lib in dvdread dvdnav avformat avcodec avutil swresample swscale; do
    for platform in appletvos appletvsimulator; do
        if [ ! -f "ThirdParty/lib/${platform}/lib${lib}.a" ]; then
            echo "MISSING: ThirdParty/lib/${platform}/lib${lib}.a"
            exit 1
        fi
    done
done
echo "All third-party libraries present."
