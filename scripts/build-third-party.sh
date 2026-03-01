#!/usr/bin/env bash
#
# build-third-party.sh
#
# Cross-compiles libdvdread, libdvdnav (via Meson), and FFmpeg for tvOS
# (appletvos arm64) and tvOS Simulator (appletvsimulator arm64).
#
# Outputs static libraries to ThirdParty/lib/{appletvos,appletvsimulator}/
# and headers to ThirdParty/include/.
#
# Prerequisites:
#   - Xcode (with tvOS SDK) and command-line tools
#   - meson, ninja (brew install meson)
#   - pkg-config (brew install pkg-config)
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

BUILD_DIR="${PROJECT_ROOT}/.build-third-party"
OUTPUT_LIB="${PROJECT_ROOT}/ThirdParty/lib"
OUTPUT_INCLUDE="${PROJECT_ROOT}/ThirdParty/include"

TVOS_MIN_VERSION="18.0"

mkdir -p "${BUILD_DIR}" "${OUTPUT_INCLUDE}"

sdk_path() { xcrun --sdk "$1" --show-sdk-path; }

# ---------------------------------------------------------------------------
# Clone repositories
# ---------------------------------------------------------------------------
clone_repos() {
    echo "==> Cloning repositories (if needed)..."
    if [ ! -d "${BUILD_DIR}/libdvdread" ]; then
        git clone https://code.videolan.org/videolan/libdvdread.git "${BUILD_DIR}/libdvdread"
    fi
    if [ ! -d "${BUILD_DIR}/libdvdnav" ]; then
        git clone https://code.videolan.org/videolan/libdvdnav.git "${BUILD_DIR}/libdvdnav"
    fi
    if [ ! -d "${BUILD_DIR}/FFmpeg" ]; then
        git clone --branch release/7.1 --depth 1 https://github.com/FFmpeg/FFmpeg.git "${BUILD_DIR}/FFmpeg"
    fi
}

# ---------------------------------------------------------------------------
# Generate a Meson cross file for a given tvOS platform
# ---------------------------------------------------------------------------
generate_meson_cross_file() {
    local platform="$1" sdk="$2" outfile="$3"
    local sysroot cc ar strip

    sysroot="$(sdk_path "${sdk}")"
    cc="$(xcrun --sdk "${sdk}" --find clang)"
    ar="$(xcrun --sdk "${sdk}" --find ar)"
    strip="$(xcrun --sdk "${sdk}" --find strip)"

    local min_flag
    if [ "${platform}" = "appletvos" ]; then
        min_flag="-mtvos-version-min=${TVOS_MIN_VERSION}"
    else
        min_flag="-mtvos-simulator-version-min=${TVOS_MIN_VERSION}"
    fi

    cat > "${outfile}" <<EOF
[binaries]
c = '${cc}'
ar = '${ar}'
strip = '${strip}'
pkgconfig = '$(which pkg-config)'

[built-in options]
c_args = ['-arch', 'arm64', '-isysroot', '${sysroot}', '${min_flag}']
c_link_args = ['-arch', 'arm64', '-isysroot', '${sysroot}', '${min_flag}']

[host_machine]
system = 'darwin'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'
EOF
}

# ---------------------------------------------------------------------------
# Build libdvdread for one platform using Meson
# ---------------------------------------------------------------------------
build_libdvdread() {
    local platform="$1" sdk="$2"
    local lib_output="${OUTPUT_LIB}/${platform}/libdvdread.a"

    if [ -f "${lib_output}" ]; then
        echo "    [libdvdread/${platform}] Already built, skipping."
        return
    fi

    echo "    [libdvdread/${platform}] Building..."

    local cross_file="${BUILD_DIR}/cross-${platform}.ini"
    generate_meson_cross_file "${platform}" "${sdk}" "${cross_file}"

    local builddir="${BUILD_DIR}/build-libdvdread-${platform}"
    local prefix="${BUILD_DIR}/install/${platform}"

    rm -rf "${builddir}"
    meson setup "${builddir}" "${BUILD_DIR}/libdvdread" \
        --cross-file "${cross_file}" \
        --prefix="${prefix}" \
        --default-library=static \
        -Dlibdvdcss=disabled \
        -Denable_docs=false

    ninja -C "${builddir}"
    ninja -C "${builddir}" install

    mkdir -p "${OUTPUT_LIB}/${platform}"
    cp "${prefix}/lib/libdvdread.a" "${lib_output}"
}

# ---------------------------------------------------------------------------
# Build libdvdnav for one platform using Meson
# ---------------------------------------------------------------------------
build_libdvdnav() {
    local platform="$1" sdk="$2"
    local lib_output="${OUTPUT_LIB}/${platform}/libdvdnav.a"

    if [ -f "${lib_output}" ]; then
        echo "    [libdvdnav/${platform}] Already built, skipping."
        return
    fi

    echo "    [libdvdnav/${platform}] Building..."

    local cross_file="${BUILD_DIR}/cross-${platform}.ini"
    local builddir="${BUILD_DIR}/build-libdvdnav-${platform}"
    local prefix="${BUILD_DIR}/install/${platform}"

    # Point pkg-config at our libdvdread install
    export PKG_CONFIG_PATH="${prefix}/lib/pkgconfig"

    rm -rf "${builddir}"
    meson setup "${builddir}" "${BUILD_DIR}/libdvdnav" \
        --cross-file "${cross_file}" \
        --prefix="${prefix}" \
        --default-library=static \
        -Denable_docs=false \
        -Denable_examples=false

    ninja -C "${builddir}"
    ninja -C "${builddir}" install

    mkdir -p "${OUTPUT_LIB}/${platform}"
    cp "${prefix}/lib/libdvdnav.a" "${lib_output}"
}

# ---------------------------------------------------------------------------
# Build FFmpeg for one platform
# ---------------------------------------------------------------------------
build_ffmpeg() {
    local platform="$1" sdk="$2"

    local all_present=true
    for lib in avformat avcodec avutil swresample swscale; do
        if [ ! -f "${OUTPUT_LIB}/${platform}/lib${lib}.a" ]; then
            all_present=false
            break
        fi
    done
    if [ "${all_present}" = true ]; then
        echo "    [ffmpeg/${platform}] Already built, skipping."
        return
    fi

    echo "    [ffmpeg/${platform}] Building..."

    local sysroot cc
    sysroot="$(sdk_path "${sdk}")"
    cc="$(xcrun --sdk "${sdk}" --find clang)"

    local prefix="${BUILD_DIR}/install/${platform}"
    local builddir="${BUILD_DIR}/build-ffmpeg-${platform}"

    local min_flag
    if [ "${platform}" = "appletvos" ]; then
        min_flag="-mtvos-version-min=${TVOS_MIN_VERSION}"
    else
        min_flag="-mtvos-simulator-version-min=${TVOS_MIN_VERSION}"
    fi

    local extra_cflags="-arch arm64 -isysroot ${sysroot} ${min_flag}"
    local extra_ldflags="-arch arm64 -isysroot ${sysroot} ${min_flag}"

    mkdir -p "${builddir}"
    pushd "${builddir}" > /dev/null

    "${BUILD_DIR}/FFmpeg/configure" \
        --prefix="${prefix}" \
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
        --disable-everything \
        --enable-decoder=mpeg2video \
        --enable-decoder=ac3 \
        --enable-decoder=dca \
        --enable-decoder=dvdsub \
        --enable-demuxer=mpeg2ps \
        --enable-protocol=file \
        --enable-swresample \
        --enable-swscale \
        --enable-static \
        --disable-shared \
        --disable-avdevice \
        --disable-postproc \
        --disable-avfilter \
        --enable-pic

    make -j"$(sysctl -n hw.ncpu)"
    make install

    popd > /dev/null

    mkdir -p "${OUTPUT_LIB}/${platform}"
    for lib in avformat avcodec avutil swresample swscale; do
        cp "${prefix}/lib/lib${lib}.a" "${OUTPUT_LIB}/${platform}/"
    done
}

# ---------------------------------------------------------------------------
# Copy headers
# ---------------------------------------------------------------------------
copy_headers() {
    echo "==> Copying headers..."
    local prefix="${BUILD_DIR}/install/appletvos"

    for dir in dvdread dvdnav libavformat libavcodec libavutil libswresample libswscale; do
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
echo " Building third-party libraries for tvOS"
echo "============================================"

clone_repos

for platform_sdk in "appletvos appletvos" "appletvsimulator appletvsimulator"; do
    read -r platform sdk <<< "${platform_sdk}"
    echo ""
    echo "--- Platform: ${platform} ---"
    build_libdvdread "${platform}" "${sdk}"
    build_libdvdnav  "${platform}" "${sdk}"
    build_ffmpeg     "${platform}" "${sdk}"
done

copy_headers

echo ""
echo "============================================"
echo " Build complete!"
echo "============================================"
