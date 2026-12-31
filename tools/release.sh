#!/bin/bash
# Release what was tried on the beta branch: tools/release.sh [version]  (e.g. 2.9.17; default: the
# last number + 1, build number + 1).
#
# The way of working: fixes go to the "beta" branch, each one tried with tools/mac-quick.sh (this Mac,
# ~30 s) and tools/ios-quick.sh (iPhone test source in LiveContainer, ~1 min), linux-test.yml for
# Linux. When it all works:
#   1. the version goes up on beta, and main takes beta as it is (fast-forward);
#   2. iPhone and Mac are built here (Dart only, about a minute) and go to the flutter-latest release
#      at once: Vzor-ios-unsigned.ipa with apps-flutter.json (LiveContainer), Vzor-macos.dmg / .pkg
#      with latest.json (the app's own update check); this Mac gets the new app too;
#   3. meanwhile "Build Vzor" on GitHub makes the other systems: Android, Windows, Linux; its end
#      waits for the iPhone and Mac files, for the numbered release. iPhone and Mac are only built here.
set -euo pipefail
cd "$(dirname "$0")/.."
export HOME=/Users/emil
unset https_proxy http_proxy HTTPS_PROXY HTTP_PROXY all_proxy ALL_PROXY
# The Mac's own gh wrapper (a function from BASH_ENV) isn't written for "set -eu": called without it.
if declare -F gh >/dev/null; then eval "_$(declare -f gh)"; gh() { ( set +eu; _gh "$@" ); }; fi
REPO=nanomolydev/Vzor
T0=$(date +%s)
# Uploads from here break off now and then: a few tries each.
# The first ones past the VPN, whose upload is ten times slower (tools/direct-proxy.py), the last as usual.
python3 tools/direct-proxy.py 2>/dev/null & DIRECT=$!
trap 'kill $DIRECT 2>/dev/null' EXIT
up() { for t in 1 2 3 4 5; do HTTPS_PROXY=$([ $t -lt 4 ] && echo http://127.0.0.1:18899) gh release upload "$@" && return 0; echo "upload failed ($t), again" >&2; sleep 10; done; return 1; }

# The full name: the short one is "heads/beta", the release tag "beta" having the same name.
[ "$(git symbolic-ref HEAD)" = refs/heads/beta ] || { echo "Run it on the beta branch." >&2; exit 1; }
git diff --quiet && git diff --cached --quiet || { echo "Uncommitted changes: commit them on beta first." >&2; exit 1; }
git fetch -q origin main refs/heads/beta
git merge-base --is-ancestor origin/main HEAD || { echo "main has commits beta lacks: git merge origin/main into beta first." >&2; exit 1; }

cur=$(grep -m1 '^version:' app/pubspec.yaml | sed 's/version: *//')
curver=${cur%+*}; curbuild=${cur#*+}
if [ "${RESUME:-}" = 1 ]; then
  # RESUME=1: the version already went up and out (an upload broke off): build and publish it again.
  ver=$curver; build=$curbuild
  notes=$(cat release-notes.txt 2>/dev/null || git log -1 --format=%s HEAD~1)
  echo "Release $ver ($build) again"
else
ver=${1:-$(echo "$curver" | awk -F. '{print $1"."$2"."$3+1}')}
build=$((curbuild + 1))
echo "Release $ver ($build), was $cur"

sed -i '' "s/^version: .*/version: $ver+$build/" app/pubspec.yaml
# What changed, for people: release-notes.txt (written for each release), else the last subject.
notes=$(cat release-notes.txt 2>/dev/null || git log -1 --format=%s origin/main..HEAD | head -1)
git add app/pubspec.yaml
git commit -q -m "$ver [skip ci]

Released from beta.

Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>"
git push -q origin refs/heads/beta:refs/heads/beta 2>&1 | grep -v -e moved -e Vzor.git || true
git push -q origin HEAD:main 2>&1 | grep -v -e moved -e Vzor.git || true
# At once, beside the builds and the uploads here (3.0.0 waited 25 minutes for them).
gh workflow run flutter.yml -R "$REPO" --ref main -f platforms="android windows linux"
echo "Build Vzor started for Android, Windows, Linux (~15 min)."
fi

OUT=$(mktemp -d /tmp/vzrel.XXXXXX)
trap 'rm -rf "$OUT"; kill $DIRECT 2>/dev/null' EXIT

# iPhone: the Dart code into the last test app (same native parts), with the release version.
IPA_OUT="$OUT/Vzor-ios-unsigned.ipa" IPA_VERSION="$ver" IPA_BUILD="$build" tools/ios-quick.sh

# Mac: the Dart code into the installed app, then that app with the release version.
tools/mac-quick.sh >/dev/null 2>&1 || { echo "Mac build failed (tools/mac-quick.sh)" >&2; exit 1; }
mkdir -p "$OUT/dmg"
NEW="$OUT/dmg/Vzor.app"
ditto /Applications/Vzor.app "$NEW"
codesign -d --entitlements - --xml "$NEW" > "$OUT/ent.plist" 2>/dev/null
plutil -replace CFBundleShortVersionString -string "$ver" "$NEW/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$build" "$NEW/Contents/Info.plist"
codesign --force --sign - --entitlements "$OUT/ent.plist" "$NEW" 2>/dev/null
codesign --verify --deep --strict "$NEW"
ln -s /Applications "$OUT/dmg/Applications"
hdiutil create -quiet -volname Vzor -srcfolder "$OUT/dmg" -ov -format UDZO "$OUT/Vzor-macos.dmg"
pkgbuild --quiet --component "$NEW" --install-location /Applications \
  --identifier "$(defaults read "$NEW/Contents/Info" CFBundleIdentifier)" --version "$ver+$build" "$OUT/Vzor-macos.pkg"
echo "Built: $(( $(date +%s) - T0 )) s"

# This Mac gets the release app.
osascript -e 'with timeout of 5 seconds' -e 'tell application "Vzor" to quit' -e 'end timeout' 2>/dev/null || true
sleep 2; pkill -x Vzor 2>/dev/null || true; sleep 1
rm -rf /tmp/Vzor-old.app
mv /Applications/Vzor.app /tmp/Vzor-old.app
ditto "$NEW" /Applications/Vzor.app
env -u https_proxy -u http_proxy -u HTTPS_PROXY -u HTTP_PROXY -u all_proxy -u ALL_PROXY -u no_proxy -u NO_PROXY -u NODE_USE_ENV_PROXY open -a /Applications/Vzor.app

up flutter-latest -R "$REPO" "$OUT/Vzor-ios-unsigned.ipa" "$OUT/Vzor-macos.dmg" "$OUT/Vzor-macos.pkg" --clobber
# The numbered release (vX.Y.Z) gets these files on GitHub's side, in "Build Vzor" (flutter.yml),
# not a second upload from here. A RESUME run with no GitHub build left to come puts them there itself.
[ "${RESUME:-}" = 1 ] && [ "${NUMBERED:-}" = 1 ] && tools/release-numbered.sh "$ver" "$OUT/Vzor-ios-unsigned.ipa" "$OUT/Vzor-macos.dmg" "$OUT/Vzor-macos.pkg"
gh release download flutter-latest -R "$REPO" -p latest.json -O "$OUT/old.json" --clobber 2>/dev/null || echo '{}' > "$OUT/old.json"
VER="$ver" NOTES="$notes" O="$OUT" python3 - <<'PY'
import json, os
o = os.environ['O']
old = json.load(open(o + '/old.json'))
plats = dict(old.get('platforms') or {})
plats['ios'] = plats['macos'] = os.environ['VER']
json.dump({'version': old.get('version', os.environ['VER']), 'notes': os.environ['NOTES'], 'platforms': plats},
          open(o + '/latest.json', 'w'), ensure_ascii=False)
PY
up flutter-latest -R "$REPO" "$OUT/latest.json" --clobber
gh release edit flutter-latest -R "$REPO" --title "Обновления Vzor (сейчас $ver)" --latest=false >/dev/null

# The LiveContainer source, on main through the API (this checkout stays on beta).
gh api "repos/$REPO/contents/apps-flutter.json?ref=main" -q .content | base64 -d > "$OUT/apps-flutter.json"
SHA=$(gh api "repos/$REPO/contents/apps-flutter.json?ref=main" -q .sha)
VER="$ver" NOTES="$notes" SIZE=$(stat -f%z "$OUT/Vzor-ios-unsigned.ipa") F="$OUT/apps-flutter.json" python3 - <<'PY'
import json, os, datetime
p = os.environ['F']
src = json.load(open(p))
src['apps'][0]['bundleIdentifier'] = 'com.nanomolydev.vzor'  # the app's id from 2.9.18 on
v = src['apps'][0]['versions'][0]
v.update(version=os.environ['VER'], size=int(os.environ['SIZE']), date=datetime.date.today().isoformat(),
         localizedDescription=os.environ['NOTES'] or v['localizedDescription'])
json.dump(src, open(p, 'w'), ensure_ascii=False, indent=2)
open(p, 'a').write('\n')
PY
gh api -X PUT "repos/$REPO/contents/apps-flutter.json" -f message="apps-flutter.json: $ver [skip ci]" \
  -f content="$(base64 -i "$OUT/apps-flutter.json")" -f sha="$SHA" -f branch=main -q .commit.sha >/dev/null
git pull -q --rebase origin main 2>/dev/null || true   # beta takes the source update too
echo "iPhone and Mac $ver are out: $(( $(date +%s) - T0 )) s"
