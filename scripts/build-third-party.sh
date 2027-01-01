#!/usr/bin/env bash
#
# build-third-party.sh
#
# Builds FFmpeg for tvOS, the tvOS Simulator and macOS (all arm64). The macOS build is
# for the package tests and tools/mac-player.
# FFmpeg must stay LGPL for the App Store: never add --enable-gpl or --enable-nonfree.
#
# Outputs Packages/DVDBridges/FFmpeg.xcframework and headers in ThirdParty/include/.
# FFmpeg is a dynamic framework, separate from the app, so that anyone can replace it with
# their own version, as the LGPL requires. See the README.
#
# Prerequisites: Xcode with the tvOS SDK
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

BUILD_DIR="${PROJECT_ROOT}/.build-third-party"
FRAMEWORKS="${BUILD_DIR}/frameworks"
XCFRAMEWORK="${PROJECT_ROOT}/Packages/DVDBridges/FFmpeg.xcframework"
OUTPUT_INCLUDE="${PROJECT_ROOT}/ThirdParty/include"

# The exact FFmpeg source in the app. The README and the app's license screen name it too.
FFMPEG_VERSION="7.1.3"
FFMPEG_COMMIT="39ee683e8fd1ef6535472c82c54c927520c52d1d"

TVOS_MIN_VERSION="18.0"
MACOS_MIN_VERSION="14.0"

# Components to include. Changing this list triggers an FFmpeg rebuild.
FFMPEG_COMPONENTS=(
    --enable-decoder=mpeg2video
    --enable-decoder=ac3
    --enable-decoder=dca
    --enable-decoder=mp2float
    --enable-decoder=pcm_dvd
    --enable-parser=mpegvideo
    --enable-parser=ac3
    --enable-parser=dca
    --enable-parser=mpegaudio
    --enable-filter=bwdif
)
FFMPEG_LIBS=(avcodec avfilter avutil swresample swscale)

mkdir -p "${BUILD_DIR}" "${OUTPUT_INCLUDE}"

sdk_path() { xcrun --sdk "$1" --show-sdk-path; }

# ---------------------------------------------------------------------------
# Clone repositories
# ---------------------------------------------------------------------------
clone_repos() {
    echo "==> Cloning repositories (if needed)..."
    local source="${BUILD_DIR}/FFmpeg"
    [ -d "${source}" ] || git init --quiet "${source}"
    if [ "$(git -C "${source}" rev-parse --verify --quiet HEAD)" != "${FFMPEG_COMMIT}" ]; then
        git -C "${source}" fetch --depth 1 https://github.com/FFmpeg/FFmpeg.git "${FFMPEG_COMMIT}"
        git -C "${source}" checkout --quiet --detach FETCH_HEAD
    fi
}

# ---------------------------------------------------------------------------
# Build FFmpeg for one platform
# ---------------------------------------------------------------------------
build_ffmpeg() {
    local platform="$1" sdk="$2"

    local framework="${FRAMEWORKS}/${platform}/FFmpeg.framework"
    local stamp="${FRAMEWORKS}/${platform}/.stamp"
    local wanted
    wanted="$(shasum < "${SCRIPT_DIR}/build-third-party.sh")"
    if [ -e "${framework}/FFmpeg" ] && [ "$(cat "${stamp}" 2>/dev/null)" = "${wanted}" ]; then
        echo "    [ffmpeg/${platform}] Already built, skipping."
        return
    fi

    echo "    [ffmpeg/${platform}] Building..."

    local sysroot cc
    sysroot="$(sdk_path "${sdk}")"
    cc="$(xcrun --sdk "${sdk}" --find clang)"

    local install="${BUILD_DIR}/install/${platform}"
    local builddir="${BUILD_DIR}/build-ffmpeg-${platform}"

    local min_flag
    if [ "${platform}" = "appletvos" ]; then
        min_flag="-mtvos-version-min=${TVOS_MIN_VERSION}"
    elif [ "${platform}" = "macosx" ]; then
        min_flag="-mmacosx-version-min=${MACOS_MIN_VERSION}"
    else
        min_flag="-mtvos-simulator-version-min=${TVOS_MIN_VERSION}"
    fi

    local extra_cflags="-arch arm64 -isysroot ${sysroot} ${min_flag}"
    local extra_ldflags="-arch arm64 -isysroot ${sysroot} ${min_flag}"

    rm -rf "${builddir}" "${install}"
    mkdir -p "${builddir}"
    pushd "${builddir}" > /dev/null

    "${BUILD_DIR}/FFmpeg/configure" \
        --prefix=/ffmpeg \
        --enable-cross-compile \
        --target-os=darwin \
        --arch=aarch64 \
        --cc="${cc}" \
        --extra-cflags="${extra_cflags}" \
        --extra-ldflags="${extra_ldflags}" \
        --sysroot="${sysroot}" \
        --disable-programs \
        --disable-doc \
        --disable-debug \
        --disable-network \
        --disable-autodetect \
        --disable-everything \
        "${FFMPEG_COMPONENTS[@]}" \
        --enable-static \
        --disable-shared \
        --disable-avdevice \
        --disable-avformat \
        --disable-postproc \
        --enable-pic

    make -j"${FFMPEG_JOBS}"
    make install DESTDIR="${install}"

    popd > /dev/null

    make_framework "${platform}" "${cc}" "${install}/ffmpeg/lib" "${framework}" \
        -arch arm64 -isysroot "${sysroot}" "${min_flag}"
    echo "${wanted}" > "${stamp}"
}

# ---------------------------------------------------------------------------
# Link the static libraries into one dynamic framework
# ---------------------------------------------------------------------------
make_framework() {
    local platform="$1" cc="$2" libs="$3" framework="$4"
    shift 4

    # macOS frameworks keep their files in Versions/A. tvOS frameworks are flat.
    local contents="${framework}" resources="${framework}" name="@rpath/FFmpeg.framework/FFmpeg"
    local supported="AppleTVOS" min_key="MinimumOSVersion" min_version="${TVOS_MIN_VERSION}"
    [ "${platform}" = "appletvsimulator" ] && supported="AppleTVSimulator"
    if [ "${platform}" = "macosx" ]; then
        contents="${framework}/Versions/A"
        resources="${contents}/Resources"
        name="@rpath/FFmpeg.framework/Versions/A/FFmpeg"
        supported="MacOSX" min_key="LSMinimumSystemVersion" min_version="${MACOS_MIN_VERSION}"
    fi
    rm -rf "${framework}"
    mkdir -p "${resources}"

    local archives=() lib
    for lib in "${FFMPEG_LIBS[@]}"; do archives+=("${libs}/lib${lib}.a"); done
    # Export the same names as FFmpeg's own shared libraries.
    "${cc}" "$@" -dynamiclib -install_name "${name}" \
        -current_version "${FFMPEG_VERSION}" -compatibility_version 7.1 \
        -Wl,-all_load "${archives[@]}" \
        -Wl,-exported_symbol,'_av*' -Wl,-exported_symbol,'_sws_*' -Wl,-exported_symbol,'_swr_*' \
        -o "${contents}/FFmpeg"

    cat > "${resources}/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleExecutable</key><string>FFmpeg</string>
    <key>CFBundleIdentifier</key><string>org.ffmpeg.FFmpeg</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>FFmpeg</string>
    <key>CFBundlePackageType</key><string>FMWK</string>
    <key>CFBundleShortVersionString</key><string>${FFMPEG_VERSION}</string>
    <key>CFBundleVersion</key><string>${FFMPEG_VERSION}</string>
    <key>CFBundleSupportedPlatforms</key><array><string>${supported}</string></array>
    <key>${min_key}</key><string>${min_version}</string>
</dict></plist>
PLIST

    # FFmpeg can call fstat, which Apple wants declared.
    cat > "${resources}/PrivacyInfo.xcprivacy" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>NSPrivacyTracking</key><false/>
    <key>NSPrivacyCollectedDataTypes</key><array/>
    <key>NSPrivacyAccessedAPITypes</key><array><dict>
        <key>NSPrivacyAccessedAPIType</key><string>NSPrivacyAccessedAPICategoryFileTimestamp</string>
        <key>NSPrivacyAccessedAPITypeReasons</key><array><string>C617.1</string></array>
    </dict></array>
</dict></plist>
PLIST

    if [ "${platform}" = "macosx" ]; then
        ln -s A "${framework}/Versions/Current"
        ln -s Versions/Current/FFmpeg "${framework}/FFmpeg"
        ln -s Versions/Current/Resources "${framework}/Resources"
    fi
}

# ---------------------------------------------------------------------------
# Copy headers
# ---------------------------------------------------------------------------
copy_headers() {
    echo "==> Copying headers..."
    local prefix="${BUILD_DIR}/install/appletvos/ffmpeg"

    for dir in libavcodec libavfilter libavutil libswresample libswscale; do
        if [ -d "${prefix}/include/${dir}" ]; then
            rm -rf "${OUTPUT_INCLUDE}/${dir}"
            cp -R "${prefix}/include/${dir}" "${OUTPUT_INCLUDE}/"
        fi
    done
    echo "    Headers copied to ${OUTPUT_INCLUDE}/"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
echo "============================================"
echo " Building third-party libraries"
echo "============================================"

clone_repos

# FFmpeg builds are independent, so run them together and share the cores.
echo ""
echo "--- FFmpeg ---"
FFMPEG_JOBS=$(( $(sysctl -n hw.ncpu) / 3 ))
[ "${FFMPEG_JOBS}" -ge 1 ] || FFMPEG_JOBS=1
pids=()
for platform in appletvos appletvsimulator macosx; do
    build_ffmpeg "${platform}" "${platform}" > "${BUILD_DIR}/ffmpeg-${platform}.log" 2>&1 &
    pids+=("$!")
done
failed=0
for pid in "${pids[@]}"; do wait "${pid}" || failed=1; done
if [ "${failed}" -ne 0 ]; then
    echo "FFmpeg build failed. See ${BUILD_DIR}/ffmpeg-*.log"
    exit 1
fi

copy_headers

echo "==> Packaging..."
rm -rf "${XCFRAMEWORK}"
xcodebuild -create-xcframework \
    -framework "${FRAMEWORKS}/appletvos/FFmpeg.framework" \
    -framework "${FRAMEWORKS}/appletvsimulator/FFmpeg.framework" \
    -framework "${FRAMEWORKS}/macosx/FFmpeg.framework" \
    -output "${XCFRAMEWORK}"

echo ""
echo "============================================"
echo " Build complete!"
echo "============================================"
