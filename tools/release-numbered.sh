#!/bin/bash
# Keep a release of its own for every version, with the version in the file names:
#   tools/release-numbered.sh VERSION FILE...   (e.g. 2.9.17 out/Vzor-macos.dmg -> Vzor-2.9.17-macos.dmg)
# "flutter-latest" stays as it is: the installed apps update from it by fixed names
# (lib/core/updater.dart). Each run overwrote it, so no earlier version was left (10.12).
# Used by tools/release.sh (iPhone, Mac) and flutter.yml (Android, Windows, Linux).
set -euo pipefail
ver=$1; shift
REPO=${REPO:-nanomolydev/Vzor}
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
for f in "$@"; do
  b=$(basename "$f")
  [ "$b" = latest.json ] && continue
  cp "$f" "$dir/${b/Vzor-/Vzor-$ver-}"
done
gh release view "v$ver" -R "$REPO" >/dev/null 2>&1 ||
  gh release create "v$ver" -R "$REPO" --target main --title "Vzor $ver" --latest \
    --notes "$(printf 'Vzor %s. Файлы для всех устройств; приложение обновляется само.\n\n' "$ver"; sed 's/^/- /' release-notes.txt 2>/dev/null)" >/dev/null
for t in 1 2 3 4 5; do gh release upload "v$ver" -R "$REPO" "$dir"/* --clobber && break; echo "upload failed ($t), again" >&2; sleep 10; done
echo "Release v$ver: $(ls "$dir" | tr '\n' ' ')"
