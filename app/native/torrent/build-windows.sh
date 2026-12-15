#!/bin/bash
# Builds the torrent engine for Windows (x64): native/torrent/out/windows/vzortorrent.dll, which goes
# next to vzor.exe. Run in Git Bash with the MSVC tools on PATH (GitHub: ilammy/msvc-dev-cmd).
# libtorrent from its official source (checksum pinned), without OpenSSL (Windows' own crypto for
# SHA-1, only HTTPS trackers go), the C++ runtime linked in (/MT).
#
# Needs: cmake, ninja, and Boost headers in BOOST_INCLUDE (a folder holding boost/).
set -euo pipefail
cd "$(dirname "$0")"
HERE=$(pwd)
LT_VERSION=2.0.11
LT_SHA=f0db58580f4f29ade6cc40fa4ba80e2c9a70c90265cd77332d3cdec37ecf1e6d
BOOST="${BOOST_INCLUDE:?a folder holding boost/}"
CACHE="${CACHE:-$HOME/.cache/vzor-torrent}"
INST="$CACHE/libtorrent-$LT_VERSION-windows-x64"
OUT="$HERE/out/windows"
mkdir -p "$CACHE" "$OUT"
if [ ! -f "$INST/lib/torrent-rasterbar.lib" ]; then
  TGZ="$CACHE/libtorrent-rasterbar-$LT_VERSION.tar.gz"
  [ -f "$TGZ" ] || curl -sSL -o "$TGZ" \
    "https://github.com/arvidn/libtorrent/releases/download/v$LT_VERSION/libtorrent-rasterbar-$LT_VERSION.tar.gz"
  echo "$LT_SHA  $TGZ" | sha256sum -c - >/dev/null || { echo "libtorrent source checksum differs" >&2; exit 1; }
  [ -d "$CACHE/src/libtorrent-rasterbar-$LT_VERSION" ] || { mkdir -p "$CACHE/src" && tar -xzf "$TGZ" -C "$CACHE/src"; }
  rm -rf "$CACHE/build-windows-x64"
  cmake -S "$CACHE/src/libtorrent-rasterbar-$LT_VERSION" -B "$CACHE/build-windows-x64" -G Ninja \
    -DCMAKE_C_COMPILER=cl -DCMAKE_CXX_COMPILER=cl -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
    -Dstatic_runtime=ON -DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded -DCMAKE_CXX_STANDARD=17 \
    -DBoost_INCLUDE_DIR="$BOOST" -DCMAKE_DISABLE_FIND_PACKAGE_OpenSSL=ON \
    -DCMAKE_DISABLE_FIND_PACKAGE_GnuTLS=ON -DCMAKE_DISABLE_FIND_PACKAGE_LibGcrypt=ON \
    -DCMAKE_INSTALL_PREFIX="$INST"
  cmake --build "$CACHE/build-windows-x64" --parallel 4 >/dev/null
  cmake --install "$CACHE/build-windows-x64" >/dev/null
fi
# The same definitions libtorrent was built with, or the ABI differs. MSVC builds have no
# pkg-config file: CMake's exported target lists them (generator expressions left out).
T=$(ls "$INST"/lib/cmake/LibtorrentRasterbar/LibtorrentRasterbarTargets.cmake)
DEFS=$(grep -m1 INTERFACE_COMPILE_DEFINITIONS "$T" | sed 's/^[^"]*"//; s/"[^"]*$//' | tr ';' '\n' \
  | grep -v '[$<>]' | grep . | sed 's/^/-D/' | tr '\n' ' ')  # -D: Git Bash would take /D for a path
echo "libtorrent definitions: $DEFS"
ls "$INST/lib"
# Windows paths for cl (Git Bash would hand it /c/Users/..., which it can't read), dash options,
# and Git Bash told not to convert them again (it made D:/a/... into D:A:\...).
W() { cygpath -m "$1"; }
MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL="*" cl -nologo -O2 -EHsc -std:c++17 -MT -LD -DTORRENT_BRIDGE_EXPORTS $DEFS -I"$(W "$INST/include")" -I"$(W "$BOOST")" \
  torrent_bridge.cpp "$(W "$INST/lib/torrent-rasterbar.lib")" ws2_32.lib iphlpapi.lib mswsock.lib advapi32.lib \
  dbghelp.lib crypt32.lib bcrypt.lib -Fe"$(W "$OUT/vzortorrent.dll")" -link -NOLOGO
ls -la "$OUT"
