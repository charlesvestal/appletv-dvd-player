#!/usr/bin/env bash
#
# build-third-party.sh
#
# Cross-compiles libdvdread, libdvdnav, and FFmpeg for tvOS (appletvos arm64)
# and the tvOS Simulator (appletvsimulator arm64). Outputs static libraries
# to ThirdParty/lib/{appletvos,appletvsimulator}/ and headers to
# ThirdParty/include/.
#
# This script is idempotent: it skips cloning repos that already exist and
# skips builds whose output libraries are already present.
#
# Usage:
#   ./scripts/build-third-party.sh
#
# Prerequisites:
#   - Xcode (with tvOS SDK) and command-line tools installed
#   - autoconf, automake, libtool, pkg-config (e.g. via Homebrew)
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

BUILD_DIR="${PROJECT_ROOT}/.build-third-party"
OUTPUT_LIB="${PROJECT_ROOT}/ThirdParty/lib"
OUTPUT_INCLUDE="${PROJECT_ROOT}/ThirdParty/include"

TVOS_MIN_VERSION="18.0"

# Platform configurations: name  arch  sdk
PLATFORMS=(
    "appletvos arm64 appletvos"
    "appletvsimulator arm64 appletvsimulator"
)

mkdir -p "${BUILD_DIR}" "${OUTPUT_INCLUDE}"

# ---------------------------------------------------------------------------
# Helper: resolve SDK path
# ---------------------------------------------------------------------------
sdk_path() {
    xcrun --sdk "$1" --show-sdk-path
}

# ---------------------------------------------------------------------------
# Helper: set up cross-compilation environment for a given platform/sdk
# ---------------------------------------------------------------------------
setup_env() {
    local platform="$1" arch="$2" sdk="$3"

    local sysroot
    sysroot="$(sdk_path "${sdk}")"

    local cc cxx
    cc="$(xcrun --sdk "${sdk}" --find clang)"
    cxx="$(xcrun --sdk "${sdk}" --find clang++)"

    local min_version_flag
    if [ "${platform}" = "appletvos" ]; then
        min_version_flag="-mtvos-version-min=${TVOS_MIN_VERSION}"
    else
        min_version_flag="-mtvos-simulator-version-min=${TVOS_MIN_VERSION}"
    fi

    local common_flags="-arch ${arch} -isysroot ${sysroot} ${min_version_flag} -fembed-bitcode"

    export CC="${cc}"
    export CXX="${cxx}"
    export CFLAGS="${common_flags}"
    export CXXFLAGS="${common_flags}"
    export LDFLAGS="${common_flags}"
    export PKG_CONFIG_PATH="${BUILD_DIR}/install/${platform}/lib/pkgconfig"
    export PKG_CONFIG_LIBDIR="${PKG_CONFIG_PATH}"
}

# ---------------------------------------------------------------------------
# Clone repositories (idempotent)
# ---------------------------------------------------------------------------
clone_repos() {
    echo "==> Cloning repositories (if needed)..."

    if [ ! -d "${BUILD_DIR}/libdvdread" ]; then
        echo "    Cloning libdvdread..."
        git clone https://code.videolan.org/videolan/libdvdread.git "${BUILD_DIR}/libdvdread"
    else
        echo "    libdvdread already cloned, skipping."
    fi

    if [ ! -d "${BUILD_DIR}/libdvdnav" ]; then
        echo "    Cloning libdvdnav..."
        git clone https://code.videolan.org/videolan/libdvdnav.git "${BUILD_DIR}/libdvdnav"
    else
        echo "    libdvdnav already cloned, skipping."
    fi

    if [ ! -d "${BUILD_DIR}/FFmpeg" ]; then
        echo "    Cloning FFmpeg (release/7.1)..."
        git clone --branch release/7.1 --depth 1 https://github.com/FFmpeg/FFmpeg.git "${BUILD_DIR}/FFmpeg"
    else
        echo "    FFmpeg already cloned, skipping."
    fi
}

# ---------------------------------------------------------------------------
# Build libdvdread for a single platform
# ---------------------------------------------------------------------------
build_libdvdread() {
    local platform="$1" arch="$2" sdk="$3"
    local prefix="${BUILD_DIR}/install/${platform}"
    local lib_output="${OUTPUT_LIB}/${platform}/libdvdread.a"

    if [ -f "${lib_output}" ]; then
        echo "    [libdvdread/${platform}] Already built, skipping."
        return
    fi

    echo "    [libdvdread/${platform}] Building..."

    setup_env "${platform}" "${arch}" "${sdk}"

    local src="${BUILD_DIR}/libdvdread"
    local build="${BUILD_DIR}/build-libdvdread-${platform}"

    mkdir -p "${build}" "${prefix}"

    pushd "${src}" > /dev/null

    if [ ! -f configure ]; then
        autoreconf -fi
    fi

    popd > /dev/null
    pushd "${build}" > /dev/null

    "${src}/configure" \
        --host="${arch}-apple-darwin" \
        --prefix="${prefix}" \
        --disable-shared \
        --enable-static \
        --without-libdvdcss \
        --disable-apidoc

    make -j"$(sysctl -n hw.ncpu)"
    make install

    popd > /dev/null

    mkdir -p "${OUTPUT_LIB}/${platform}"
    cp "${prefix}/lib/libdvdread.a" "${lib_output}"
}

# ---------------------------------------------------------------------------
# Build libdvdnav for a single platform
# ---------------------------------------------------------------------------
build_libdvdnav() {
    local platform="$1" arch="$2" sdk="$3"
    local prefix="${BUILD_DIR}/install/${platform}"
    local lib_output="${OUTPUT_LIB}/${platform}/libdvdnav.a"

    if [ -f "${lib_output}" ]; then
        echo "    [libdvdnav/${platform}] Already built, skipping."
        return
    fi

    echo "    [libdvdnav/${platform}] Building..."

    setup_env "${platform}" "${arch}" "${sdk}"

    # libdvdnav depends on libdvdread; point pkg-config at it
    export PKG_CONFIG_PATH="${BUILD_DIR}/install/${platform}/lib/pkgconfig"

    local src="${BUILD_DIR}/libdvdnav"
    local build="${BUILD_DIR}/build-libdvdnav-${platform}"

    mkdir -p "${build}" "${prefix}"

    pushd "${src}" > /dev/null

    if [ ! -f configure ]; then
        autoreconf -fi
    fi

    popd > /dev/null
    pushd "${build}" > /dev/null

    "${src}/configure" \
        --host="${arch}-apple-darwin" \
        --prefix="${prefix}" \
        --disable-shared \
        --enable-static \
        --disable-apidoc

    make -j"$(sysctl -n hw.ncpu)"
    make install

    popd > /dev/null

    mkdir -p "${OUTPUT_LIB}/${platform}"
    cp "${prefix}/lib/libdvdnav.a" "${lib_output}"
}

# ---------------------------------------------------------------------------
# Build FFmpeg for a single platform
# ---------------------------------------------------------------------------
build_ffmpeg() {
    local platform="$1" arch="$2" sdk="$3"
    local prefix="${BUILD_DIR}/install/${platform}"

    # Check if all FFmpeg libs are already present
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

    setup_env "${platform}" "${arch}" "${sdk}"

    local sysroot
    sysroot="$(sdk_path "${sdk}")"

    local src="${BUILD_DIR}/FFmpeg"
    local build="${BUILD_DIR}/build-ffmpeg-${platform}"

    mkdir -p "${build}" "${prefix}"

    pushd "${build}" > /dev/null

    local extra_cflags="-arch ${arch} -isysroot ${sysroot} -fembed-bitcode"
    local extra_ldflags="-arch ${arch} -isysroot ${sysroot}"

    if [ "${platform}" = "appletvos" ]; then
        extra_cflags+=" -mtvos-version-min=${TVOS_MIN_VERSION}"
        extra_ldflags+=" -mtvos-version-min=${TVOS_MIN_VERSION}"
    else
        extra_cflags+=" -mtvos-simulator-version-min=${TVOS_MIN_VERSION}"
        extra_ldflags+=" -mtvos-simulator-version-min=${TVOS_MIN_VERSION}"
    fi

    "${src}/configure" \
        --prefix="${prefix}" \
        --enable-cross-compile \
        --target-os=darwin \
        --arch="${arch}" \
        --cc="${CC}" \
        --cxx="${CXX}" \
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
        --disable-encoders \
        --disable-muxers \
        --disable-bsfs \
        --disable-filters \
        --disable-devices \
        --disable-protocols \
        --enable-protocol=file \
        --enable-pic \
        --pkg-config-flags="--static"

    make -j"$(sysctl -n hw.ncpu)"
    make install

    popd > /dev/null

    mkdir -p "${OUTPUT_LIB}/${platform}"
    for lib in avformat avcodec avutil swresample swscale; do
        cp "${prefix}/lib/lib${lib}.a" "${OUTPUT_LIB}/${platform}/"
    done
}

# ---------------------------------------------------------------------------
# Copy headers (once, from the first platform build)
# ---------------------------------------------------------------------------
copy_headers() {
    echo "==> Copying headers..."

    local prefix="${BUILD_DIR}/install/appletvos"

    if [ -d "${prefix}/include/dvdread" ]; then
        cp -R "${prefix}/include/dvdread" "${OUTPUT_INCLUDE}/"
    fi
    if [ -d "${prefix}/include/dvdnav" ]; then
        cp -R "${prefix}/include/dvdnav" "${OUTPUT_INCLUDE}/"
    fi
    for dir in libavformat libavcodec libavutil libswresample libswscale; do
        if [ -d "${prefix}/include/${dir}" ]; then
            cp -R "${prefix}/include/${dir}" "${OUTPUT_INCLUDE}/"
        fi
    done

    echo "    Headers copied to ${OUTPUT_INCLUDE}/"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
main() {
    echo "============================================"
    echo " Building third-party libraries for tvOS"
    echo "============================================"

    clone_repos

    for entry in "${PLATFORMS[@]}"; do
        read -r platform arch sdk <<< "${entry}"

        echo ""
        echo "--- Platform: ${platform} (${arch}) ---"

        build_libdvdread "${platform}" "${arch}" "${sdk}"
        build_libdvdnav  "${platform}" "${arch}" "${sdk}"
        build_ffmpeg     "${platform}" "${arch}" "${sdk}"
    done

    copy_headers

    echo ""
    echo "============================================"
    echo " Build complete!"
    echo " Libraries: ${OUTPUT_LIB}/"
    echo " Headers:   ${OUTPUT_INCLUDE}/"
    echo "============================================"
}

main "$@"
