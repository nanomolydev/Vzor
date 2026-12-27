#!/bin/bash
# The APT repository: a flat one in the "apt" GitHub release, signed with the Vzor APT key
# (public part: docs/apt/vzor.gpg, on the site; private: the APT_SIGNING_KEY secret).
#   .github/apt-publish.sh Vzor-linux-amd64.deb     (env: APT_SIGNING_KEY, GH_TOKEN)
# Systems add it as (docs/install.sh does it):
#   deb [arch=amd64 signed-by=/usr/share/keyrings/vzor.gpg] https://github.com/nanomolydev/Vzor/releases/download/apt ./
# and get new versions with apt upgrade. Only the newest package is kept.
set -euo pipefail
deb=$(realpath "$1")
REPO=${REPO:-nanomolydev/Vzor}
[ -n "${APT_SIGNING_KEY:-}" ] || { echo "::warning::APT_SIGNING_KEY not set, the APT repository not updated"; exit 0; }
w=$(mktemp -d)
export GNUPGHOME="$w/gnupg"; mkdir -m 700 "$GNUPGHOME"
printf '%s\n' "$APT_SIGNING_KEY" | gpg --batch --quiet --import
name=$(bash "$(dirname "$0")/apt-repo.sh" "$deb" "$w/repo" | tail -1)
cd "$w/repo"; cat Packages

gh release view apt -R "$REPO" >/dev/null 2>&1 ||
  gh release create apt -R "$REPO" --target 87cfaae1e51505ed418e2e82f1faccec11f21b0a --prerelease --title "APT" \
    --notes "Репозиторий для Debian и Ubuntu, ставится командой с https://nanomolydev.github.io/Vzor/computer/" >/dev/null
# The package first, then the index that names it.
for t in 1 2 3 4 5; do gh release upload apt -R "$REPO" "$name" --clobber && break; sleep 10; done
for t in 1 2 3 4 5; do gh release upload apt -R "$REPO" Packages Packages.gz Release InRelease Release.gpg --clobber && break; sleep 10; done
for old in $(gh release view apt -R "$REPO" --json assets -q '.assets[].name' | grep '^vzor_.*\.deb$' | grep -vx "$name"); do
  gh release delete-asset apt -R "$REPO" "$old" -y
done
echo "APT: $name"
