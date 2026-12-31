#!/usr/bin/env bash
set -euo pipefail
for lib in avcodec avfilter avutil swresample swscale; do
    for platform in appletvos appletvsimulator macosx; do
        if [ ! -f "ThirdParty/lib/${platform}/lib${lib}.a" ]; then
            echo "MISSING: ThirdParty/lib/${platform}/lib${lib}.a"
            exit 1
        fi
    done
done
echo "All third-party libraries present."
