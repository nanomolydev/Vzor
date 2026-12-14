#!/bin/bash
# Builds the torrent engine for the Mac: libvzortorrent.dylib in app/native/torrent/out/macos.
# libtorrent is built here from its official source (arvidn/libtorrent, checksum pinned), and
# linked into the library together with OpenSSL, so nothing prebuilt from elsewhere goes in.
#
# Needs: cmake and ninja on PATH (pip install cmake ninja is enough), Homebrew boost and openssl@3.
# The built libtorrent is kept in ~/.cache/vzor-torrent and reused.
set -euo pipefail
cd "$(dirname "$0")"
HERE=$(pwd)
LT_VERSION=2.0.11
LT_SHA=f0db58580f4f29ade6cc40fa4ba80e2c9a70c90265cd77332d3cdec37ecf1e6d
ARCH="${ARCH:-arm64}"
BREW=$(brew --prefix)
SSL="$BREW/opt/openssl@3"
CACHE="$HOME/.cache/vzor-torrent"
INST="$CACHE/libtorrent-$LT_VERSION-macos-$ARCH"
OUT="$HERE/out/macos"
mkdir -p "$CACHE" "$OUT"

if [ ! -f "$INST/lib/libtorrent-rasterbar.a" ]; then
  TGZ="$CACHE/libtorrent-rasterbar-$LT_VERSION.tar.gz"
  [ -f "$TGZ" ] || curl -sSL -o "$TGZ" \
    "https://github.com/arvidn/libtorrent/releases/download/v$LT_VERSION/libtorrent-rasterbar-$LT_VERSION.tar.gz"
  echo "$LT_SHA  $TGZ" | shasum -a 256 -c - >/dev/null || { echo "libtorrent source checksum differs" >&2; exit 1; }
  rm -rf "$CACHE/src" && mkdir -p "$CACHE/src" && tar -xzf "$TGZ" -C "$CACHE/src"
  cmake -S "$CACHE/src/libtorrent-rasterbar-$LT_VERSION" -B "$CACHE/build-$ARCH" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DCMAKE_OSX_ARCHITECTURES="$ARCH" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=11.0 -DCMAKE_CXX_STANDARD=17 \
    -DBoost_INCLUDE_DIR="$BREW/opt/boost/include" -DOPENSSL_ROOT_DIR="$SSL" -DOPENSSL_USE_STATIC_LIBS=ON \
    -DCMAKE_INSTALL_PREFIX="$INST" >/dev/null
  cmake --build "$CACHE/build-$ARCH" --parallel 8 >/dev/null
  cmake --install "$CACHE/build-$ARCH" >/dev/null
fi

# The same definitions libtorrent was built with (its pkg-config file), or the ABI differs.
clang++ -std=c++17 -O2 -fexceptions -fPIC -shared -arch "$ARCH" -mmacosx-version-min=11.0 \
  -DTORRENT_BRIDGE_EXPORTS -DBOOST_ASIO_ENABLE_CANCELIO -DBOOST_ASIO_NO_DEPRECATED \
  -DTORRENT_USE_OPENSSL -DTORRENT_USE_LIBCRYPTO -DTORRENT_SSL_PEERS -DOPENSSL_NO_SSL2 \
  -I"$INST/include" -I"$SSL/include" -I"$BREW/opt/boost/include" \
  torrent_bridge.cpp "$INST/lib/libtorrent-rasterbar.a" "$SSL/lib/libssl.a" "$SSL/lib/libcrypto.a" \
  -framework CoreFoundation -framework SystemConfiguration -framework Security \
  -install_name @rpath/libvzortorrent.dylib -o "$OUT/libvzortorrent.dylib"
strip -x "$OUT/libvzortorrent.dylib"
echo "built $OUT/libvzortorrent.dylib ($(du -h "$OUT/libvzortorrent.dylib" | cut -f1))"
