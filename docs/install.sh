#!/bin/sh
# Vzor for Linux in one command:
#   curl -fsSL https://nanomolydev.github.io/Vzor/install.sh | sh
# Debian, Ubuntu, Mint and the like: adds the Vzor APT repository (signed, key at
# https://nanomolydev.github.io/Vzor/apt/vzor.gpg) and installs the "vzor" package; new versions
# then come with apt upgrade. Other systems: the AppImage into ~/.local/bin with a menu entry.
# Source: https://github.com/nanomolydev/Vzor (docs/install.sh, .github/apt-publish.sh).
set -eu
rel=https://github.com/nanomolydev/Vzor/releases/download
[ "$(uname -m)" = x86_64 ] || { echo "Vzor: Linux builds are x86_64 (amd64) only for now."; exit 1; }

if command -v apt-get >/dev/null 2>&1 && command -v dpkg >/dev/null 2>&1; then
  sudo=; [ "$(id -u)" = 0 ] || sudo=sudo
  echo "Vzor: adding the APT repository (sudo may ask for your password)..."
  curl -fsSL https://nanomolydev.github.io/Vzor/apt/vzor.gpg | $sudo tee /usr/share/keyrings/vzor.gpg >/dev/null
  echo "deb [arch=amd64 signed-by=/usr/share/keyrings/vzor.gpg] $rel/apt ./" | $sudo tee /etc/apt/sources.list.d/vzor.list >/dev/null
  $sudo apt-get update -q
  $sudo apt-get install -y vzor
  echo "Vzor: installed. Find it in the menu or run: vzor"
  echo "Updates come with: sudo apt upgrade"
  exit 0
fi

bin="$HOME/.local/bin"; apps="$HOME/.local/share/applications"; icons="$HOME/.local/share/icons/hicolor/256x256/apps"
mkdir -p "$bin" "$apps" "$icons"
echo "Vzor: downloading the AppImage..."
curl -fL --progress-bar -o "$bin/Vzor.AppImage.part" "$rel/flutter-latest/Vzor-linux-x86_64.AppImage"
mv "$bin/Vzor.AppImage.part" "$bin/Vzor.AppImage"
chmod +x "$bin/Vzor.AppImage"
curl -fsSL -o "$icons/vzor.png" https://nanomolydev.github.io/Vzor/icon.png || true
printf '[Desktop Entry]\nType=Application\nName=Vzor\nExec="%s" %%U\nIcon=vzor\nCategories=AudioVideo;Video;Player;\nMimeType=x-scheme-handler/vzor;\nTerminal=false\n' \
  "$bin/Vzor.AppImage" > "$apps/vzor.desktop"
command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "$apps" 2>/dev/null || true
echo "Vzor: installed to $bin/Vzor.AppImage, it is in the menu. Run this command again to update."
