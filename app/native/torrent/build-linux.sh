#!/bin/bash
# Builds the torrent engine for Linux (x86_64): native/torrent/out/linux/libvzortorrent.so, which
# .github/linux-package.sh puts next to the program. libtorrent from its official source (checksum
# pinned), without OpenSSL (its own SHA-1 and RC4, only HTTPS trackers go), the C++ runtime linked in
# so it runs on older systems too.
#
# Needs: g++, cmake, ninja and Boost headers (libboost-dev).
set -euo pipefail
cd "$(dirname "$0")"
HERE=$(pwd)
LT_VERSION=2.0.11
LT_SHA=f0db58580f4f29ade6cc40fa4ba80e2c9a70c90265cd77332d3cdec37ecf1e6d
CACHE="${CACHE:-$HOME/.cache/vzor-torrent}"
INST="$CACHE/libtorrent-$LT_VERSION-linux-x64"
OUT="$HERE/out/linux"
mkdir -p "$CACHE" "$OUT"
if [ ! -f "$INST/lib/libtorrent-rasterbar.a" ] && [ ! -f "$INST/lib64/libtorrent-rasterbar.a" ]; then
  TGZ="$CACHE/libtorrent-rasterbar-$LT_VERSION.tar.gz"
  [ -f "$TGZ" ] || curl -sSL -o "$TGZ" \
    "https://github.com/arvidn/libtorrent/releases/download/v$LT_VERSION/libtorrent-rasterbar-$LT_VERSION.tar.gz"
  echo "$LT_SHA  $TGZ" | sha256sum -c - >/dev/null || { echo "libtorrent source checksum differs" >&2; exit 1; }
  [ -d "$CACHE/src/libtorrent-rasterbar-$LT_VERSION" ] || { mkdir -p "$CACHE/src" && tar -xzf "$TGZ" -C "$CACHE/src"; }
  rm -rf "$CACHE/build-linux-x64"
  cmake -S "$CACHE/src/libtorrent-rasterbar-$LT_VERSION" -B "$CACHE/build-linux-x64" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
    -DCMAKE_CXX_STANDARD=17 -DCMAKE_DISABLE_FIND_PACKAGE_OpenSSL=ON -DCMAKE_DISABLE_FIND_PACKAGE_GnuTLS=ON \
    -DCMAKE_DISABLE_FIND_PACKAGE_LibGcrypt=ON -DCMAKE_INSTALL_PREFIX="$INST" >/dev/null
  cmake --build "$CACHE/build-linux-x64" --parallel "$(nproc)" >/dev/null
  cmake --install "$CACHE/build-linux-x64" >/dev/null
fi
LIBDIR=$(ls -d "$INST"/lib* | head -1)
DEFS=$(grep '^Cflags:' "$LIBDIR/pkgconfig/libtorrent-rasterbar.pc" | tr ' ' '\n' | grep '^-D' | tr '\n' ' ')
g++ -std=c++17 -O2 -fexceptions -fPIC -shared -DTORRENT_BRIDGE_EXPORTS $DEFS -I"$INST/include" \
  torrent_bridge.cpp "$LIBDIR/libtorrent-rasterbar.a" -static-libstdc++ -static-libgcc -lpthread \
  -Wl,-soname,libvzortorrent.so -Wl,--gc-sections -s -o "$OUT/libvzortorrent.so"
echo "built $OUT/libvzortorrent.so ($(du -h "$OUT/libvzortorrent.so" | cut -f1))"
