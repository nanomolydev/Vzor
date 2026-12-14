#!/bin/bash
# Builds the torrent engine for Android: libvzortorrent.so for arm64-v8a and armeabi-v7a into
# app/android/app/src/main/jniLibs, where the APK build takes it (flutter.yml runs this first).
# libtorrent from its official source (checksum pinned), without OpenSSL (its own SHA-1 and RC4,
# only HTTPS trackers go), the C++ runtime linked in.
#
# Needs: the Android NDK (ANDROID_NDK_HOME or ANDROID_NDK_ROOT), cmake and ninja, and Boost
# headers in BOOST_INCLUDE (a folder holding boost/).
set -euo pipefail
cd "$(dirname "$0")"
HERE=$(pwd)
LT_VERSION=2.0.11
LT_SHA=f0db58580f4f29ade6cc40fa4ba80e2c9a70c90265cd77332d3cdec37ecf1e6d
NDK="${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-}}"
[ -d "$NDK" ] || { echo "no Android NDK (ANDROID_NDK_HOME)" >&2; exit 1; }
BOOST="${BOOST_INCLUDE:?a folder holding boost/}"
CACHE="${CACHE:-$HOME/.cache/vzor-torrent}"
API=24
JNI="$HERE/../../android/app/src/main/jniLibs"
mkdir -p "$CACHE"
TGZ="$CACHE/libtorrent-rasterbar-$LT_VERSION.tar.gz"
[ -f "$TGZ" ] || curl -sSL -o "$TGZ" \
  "https://github.com/arvidn/libtorrent/releases/download/v$LT_VERSION/libtorrent-rasterbar-$LT_VERSION.tar.gz"
echo "$LT_SHA  $TGZ" | shasum -a 256 -c - >/dev/null || { echo "libtorrent source checksum differs" >&2; exit 1; }
[ -d "$CACHE/src/libtorrent-rasterbar-$LT_VERSION" ] || { mkdir -p "$CACHE/src" && tar -xzf "$TGZ" -C "$CACHE/src"; }

for ABI in ${ABIS:-arm64-v8a armeabi-v7a}; do
  INST="$CACHE/libtorrent-$LT_VERSION-android-$ABI"
  if [ ! -f "$INST/lib/libtorrent-rasterbar.a" ]; then
    rm -rf "$CACHE/build-android-$ABI"
    cmake -S "$CACHE/src/libtorrent-rasterbar-$LT_VERSION" -B "$CACHE/build-android-$ABI" -G Ninja \
      -DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake" -DANDROID_ABI=$ABI \
      -DANDROID_PLATFORM=android-$API -DANDROID_STL=c++_static -DCMAKE_BUILD_TYPE=Release \
      -DBUILD_SHARED_LIBS=OFF -DCMAKE_CXX_STANDARD=17 -DBoost_INCLUDE_DIR="$BOOST" \
      -DCMAKE_DISABLE_FIND_PACKAGE_OpenSSL=ON -DCMAKE_DISABLE_FIND_PACKAGE_GnuTLS=ON \
      -DCMAKE_DISABLE_FIND_PACKAGE_LibGcrypt=ON -DCMAKE_INSTALL_PREFIX="$INST" >/dev/null
    cmake --build "$CACHE/build-android-$ABI" --parallel 8 >/dev/null
    cmake --install "$CACHE/build-android-$ABI" >/dev/null
  fi
  DEFS=$(grep '^Cflags:' "$INST/lib/pkgconfig/libtorrent-rasterbar.pc" | tr ' ' '\n' | grep '^-D' | tr '\n' ' ')
  case $ABI in arm64-v8a) T=aarch64-linux-android ;; armeabi-v7a) T=armv7a-linux-androideabi ;; x86_64) T=x86_64-linux-android ;; esac
  CXX=$(ls -d "$NDK"/toolchains/llvm/prebuilt/*/bin | head -1)/${T}${API}-clang++
  mkdir -p "$JNI/$ABI"
  "$CXX" -std=c++17 -O2 -fexceptions -fPIC -shared -DTORRENT_BRIDGE_EXPORTS $DEFS \
    -I"$INST/include" -I"$BOOST" torrent_bridge.cpp "$INST/lib/libtorrent-rasterbar.a" \
    -static-libstdc++ -llog -Wl,-soname,libvzortorrent.so -Wl,--gc-sections -s -o "$JNI/$ABI/libvzortorrent.so"
  echo "built $JNI/$ABI/libvzortorrent.so ($(du -h "$JNI/$ABI/libvzortorrent.so" | cut -f1))"
done
