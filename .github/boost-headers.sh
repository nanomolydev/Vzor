#!/bin/bash
# Boost headers (all libtorrent needs: it is built against header-only Boost) into $1/boost, for
# systems without a package of them (Windows). Kept in ~/.cache/vzor-torrent.
set -euo pipefail
V=1.86.0; U=${V//./_}
C="$HOME/.cache/vzor-torrent/boost_$U"
if [ ! -d "$C/boost" ]; then
  mkdir -p "$HOME/.cache/vzor-torrent"
  curl -fsSL -o "$HOME/.cache/vzor-torrent/boost.tar.gz" "https://archives.boost.io/release/$V/source/boost_$U.tar.gz"
  tar -xzf "$HOME/.cache/vzor-torrent/boost.tar.gz" -C "$HOME/.cache/vzor-torrent" "boost_$U/boost"
  rm "$HOME/.cache/vzor-torrent/boost.tar.gz"
fi
mkdir -p "$1" && cp -r "$C/boost" "$1/"
