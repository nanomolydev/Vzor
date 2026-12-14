#!/bin/bash
# Builds the torrent engine for the iPhone: libvzortorrent.dylib in app/native/torrent/out/ios,
# on this Mac without Xcode (Command Line Tools and the iPhone SDK in ~/Library/Developer/vzor-ios,
# see tools/ios-quick.sh). libtorrent from its official source (checksum pinned, as for the Mac),
# without OpenSSL: its own SHA-1 and RC4 (peer encryption stays), only HTTPS trackers go, and the
# app gives HTTP and UDP ones. tools/ios-native/build.sh puts it into the app.
#
# Needs: cmake and ninja on PATH, Homebrew boost (headers only).
set -euo pipefail
cd "$(dirname "$0")"
HERE=$(pwd)
LT_VERSION=2.0.11
LT_SHA=f0db58580f4f29ade6cc40fa4ba80e2c9a70c90265cd77332d3cdec37ecf1e6d
SDK="$HOME/Library/Developer/vzor-ios/iPhoneOS16.5.sdk"
BREW=$(brew --prefix)
CACHE="$HOME/.cache/vzor-torrent"
INST="$CACHE/libtorrent-$LT_VERSION-ios-arm64"
OUT="$HERE/out/ios"
MIN=15.0
mkdir -p "$CACHE" "$OUT"

if [ ! -f "$INST/lib/libtorrent-rasterbar.a" ]; then
  TGZ="$CACHE/libtorrent-rasterbar-$LT_VERSION.tar.gz"
  [ -f "$TGZ" ] || curl -sSL -o "$TGZ" \
    "https://github.com/arvidn/libtorrent/releases/download/v$LT_VERSION/libtorrent-rasterbar-$LT_VERSION.tar.gz"
  echo "$LT_SHA  $TGZ" | shasum -a 256 -c - >/dev/null || { echo "libtorrent source checksum differs" >&2; exit 1; }
  [ -d "$CACHE/src/libtorrent-rasterbar-$LT_VERSION" ] || { mkdir -p "$CACHE/src" && tar -xzf "$TGZ" -C "$CACHE/src"; }
  rm -rf "$CACHE/build-ios-arm64"
  cmake -S "$CACHE/src/libtorrent-rasterbar-$LT_VERSION" -B "$CACHE/build-ios-arm64" -G Ninja \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$SDK" -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=$MIN -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
    -DCMAKE_CXX_STANDARD=17 -DBoost_INCLUDE_DIR="$BREW/opt/boost/include" \
    -DCMAKE_DISABLE_FIND_PACKAGE_OpenSSL=ON -DCMAKE_DISABLE_FIND_PACKAGE_GnuTLS=ON \
    -DCMAKE_DISABLE_FIND_PACKAGE_LibGcrypt=ON -Ddeprecated-functions=ON \
    -DCMAKE_INSTALL_PREFIX="$INST" >/dev/null
  cmake --build "$CACHE/build-ios-arm64" --parallel 8 >/dev/null
  cmake --install "$CACHE/build-ios-arm64" >/dev/null
fi

# The same definitions libtorrent was built with (its pkg-config file), or the ABI differs.
DEFS=$(grep '^Cflags:' "$INST/lib/pkgconfig/libtorrent-rasterbar.pc" | tr ' ' '\n' | grep '^-D' | tr '\n' ' ')
xcrun clang++ -std=c++17 -O2 -fexceptions -fPIC -shared -arch arm64 -isysroot "$SDK" -miphoneos-version-min=$MIN \
  -DTORRENT_BRIDGE_EXPORTS $DEFS -I"$INST/include" -I"$BREW/opt/boost/include" \
  torrent_bridge.cpp "$INST/lib/libtorrent-rasterbar.a" \
  -framework CoreFoundation -framework SystemConfiguration -framework Security \
  -install_name @rpath/libvzortorrent.dylib -o "$OUT/libvzortorrent.dylib"
strip -x "$OUT/libvzortorrent.dylib"
echo "built $OUT/libvzortorrent.dylib ($(du -h "$OUT/libvzortorrent.dylib" | cut -f1)), defs: $DEFS"
