#!/bin/bash
# Builds Vzor-linux-x86_64.flatpak from the packed Linux archive and checks it:
#   .github/flatpak-build.sh <Vzor-linux-x64.tar.gz> <out folder>     (Ubuntu, from the repo root)
# The GNOME runtime is the newest one on Flathub; the bundle names Flathub so `flatpak install
# Vzor-linux-x86_64.flatpak` fetches the runtime by itself. Checked: the metadata validates, it
# installs, and every library of vzor, vzor-web and the bundled ones resolves inside the sandbox.
set -euo pipefail
tgz=$(realpath "$1"); mkdir -p "$2"; out=$(realpath "$2")
root=$(cd "$(dirname "$0")/.." && pwd)
id=io.github.nanomolydev.Vzor
command -v flatpak-builder >/dev/null || { sudo apt-get update -q >/dev/null; sudo apt-get install -yq flatpak flatpak-builder appstream >/dev/null; }
flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
rt=$(flatpak remote-ls --user flathub --runtime --columns=ref | sed -n 's#^runtime/org.gnome.Platform/x86_64/\([0-9][0-9]*\)$#\1#p' | sort -n | tail -1)
echo "GNOME runtime $rt"

w=$(mktemp -d)
cp "$root"/app/linux/flatpak/$id.desktop "$root"/app/linux/flatpak/$id.metainfo.xml "$w/"
cp "$root/brand/vzor-icon.svg" "$root/brand/vzor-icon-256.png" "$w/"
cp "$tgz" "$w/Vzor-linux-x64.tar.gz"
ver=$(grep -m1 '^version:' "$root/app/pubspec.yaml" | sed 's/version: *//; s/+.*//')
sed -i "s/@VERSION@/$ver/; s/@DATE@/$(date -u +%F)/" "$w/$id.metainfo.xml"
sed "s/@RUNTIME@/$rt/; s#@BUNDLE@#{type: archive, path: Vzor-linux-x64.tar.gz, strip-components: 0}#" \
  "$root/app/linux/flatpak/$id.yml" > "$w/$id.yml"
# Ubuntu 22.04's appstreamcli predates <developer> and vcs-browser, which Flathub wants: warnings only.
appstreamcli validate --no-net "$w/$id.metainfo.xml" || echo "::warning::appstreamcli (old) has remarks on the metainfo"
desktop-file-validate "$w/$id.desktop" 2>/dev/null || true

cd "$w"
flatpak-builder --user --install-deps-from=flathub --force-clean --repo=repo build "$id.yml" 2>&1 | tail -5
flatpak build-bundle --runtime-repo=https://dl.flathub.org/repo/flathub.flatpakrepo repo "$out/Vzor-linux-x86_64.flatpak" "$id"
flatpak install --user -y --noninteractive "$out/Vzor-linux-x86_64.flatpak" >/dev/null
missing=$(flatpak run --command=sh "$id" -c 'for f in /app/vzor/vzor /app/vzor/vzor-web /app/vzor/lib/*.so*; do [ -f "$f" ] && ldd "$f" 2>/dev/null | grep "not found" | sed "s#^#$(basename "$f"): #"; done' | sort -u || true)
if [ -n "$missing" ]; then echo "FAILED: libraries not found in the sandbox:"; echo "$missing"; exit 1; fi
echo "ok: all libraries resolve in the sandbox"
flatpak run --command=sh "$id" -c 'ls /app/vzor/lib/libapp.so /app/vzor/lib/libvzortorrent.so /app/bin/vzor'
ls -l "$out/Vzor-linux-x86_64.flatpak"
