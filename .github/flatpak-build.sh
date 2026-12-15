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
command -v flatpak >/dev/null || { sudo apt-get update -q >/dev/null; sudo apt-get install -yq flatpak >/dev/null; }
flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
# The builder from Flathub: Ubuntu's flatpak-builder is too old for current runtimes (it calls
# appstream-compose, gone from them), and this one has Flathub's own linter.
command -v dbus-run-session >/dev/null || sudo apt-get install -yq dbus >/dev/null
flatpak install --user -y --noninteractive flathub org.flatpak.Builder >/dev/null
# A CI machine has no session bus, which the builder wants: one for each run.
fb() { dbus-run-session -- flatpak run --filesystem=host org.flatpak.Builder "$@"; }
lint() { dbus-run-session -- flatpak run --filesystem=host --command=flatpak-builder-lint org.flatpak.Builder "$@"; }
rt=$(flatpak remote-ls --user flathub --runtime --columns=ref | sed -n 's#^runtime/org.gnome.Platform/x86_64/\([0-9][0-9]*\)$#\1#p' | sort -n | tail -1)
echo "GNOME runtime $rt"
# Installed here rather than by the builder from inside its sandbox.
flatpak install --user -y --noninteractive flathub "org.gnome.Platform//$rt" "org.gnome.Sdk//$rt" >/dev/null

w=$(mktemp -d "${RUNNER_TEMP:-$HOME}/flatpak.XXXXXX")  # not /tmp: the builder runs in its sandbox, which does not see it
cp "$root"/app/linux/flatpak/$id.desktop "$root"/app/linux/flatpak/$id.metainfo.xml "$w/"
cp "$root/brand/vzor-icon.svg" "$root/brand/vzor-icon-256.png" "$w/"
cp "$tgz" "$w/Vzor-linux-x64.tar.gz"
ver=$(grep -m1 '^version:' "$root/app/pubspec.yaml" | sed 's/version: *//; s/+.*//')
sed -i "s/@VERSION@/$ver/; s/@DATE@/$(date -u +%F)/" "$w/$id.metainfo.xml"
sed "s/@RUNTIME@/$rt/; s#@BUNDLE@#{type: archive, path: Vzor-linux-x64.tar.gz, strip-components: 0}#" \
  "$root/app/linux/flatpak/$id.yml" > "$w/$id.yml"
dbus-run-session -- flatpak run --filesystem=host --command=appstreamcli org.flatpak.Builder validate --no-net "$w/$id.metainfo.xml" ||
  { echo "metainfo does not validate"; exit 1; }

cd "$w"
fb --user --force-clean --repo=repo build "$id.yml" 2>&1 | tail -5
test -d repo/refs || { echo "the build made no repository"; exit 1; }
# Flathub's linter on the manifest and the built repository (remarks shown, not fatal here: some
# only matter for the Flathub submission, e.g. building from the release URL).
lint manifest "$id.yml" || echo "::warning::flatpak-builder-lint has remarks on the manifest"
lint repo repo || echo "::warning::flatpak-builder-lint has remarks on the build"
flatpak build-bundle --runtime-repo=https://dl.flathub.org/repo/flathub.flatpakrepo repo "$out/Vzor-linux-x86_64.flatpak" "$id"
flatpak install --user -y --noninteractive "$out/Vzor-linux-x86_64.flatpak" >/dev/null
missing=$(flatpak run --command=sh "$id" -c 'for f in /app/vzor/vzor /app/vzor/vzor-web /app/vzor/lib/*.so*; do [ -f "$f" ] && ldd "$f" 2>/dev/null | grep "not found" | sed "s#^#$(basename "$f"): #"; done' | sort -u || true)
if [ -n "$missing" ]; then echo "FAILED: libraries not found in the sandbox:"; echo "$missing"; exit 1; fi
echo "ok: all libraries resolve in the sandbox"
flatpak run --command=sh "$id" -c 'ls /app/vzor/lib/libapp.so /app/vzor/lib/libvzortorrent.so /app/bin/vzor'
ls -l "$out/Vzor-linux-x86_64.flatpak"
