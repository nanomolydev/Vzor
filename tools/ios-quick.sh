#!/bin/bash
# Quick iPhone test build on this Mac, no Xcode (Command Line Tools, ~/flutter and Theos's iPhone
# SDK are enough): only the Dart code is compiled (about 20 s) and put into the last iPhone test
# app, which then goes to the "beta" pre-release and apps-test.json, as ios-test.yml does.
#
# The last app must have the same native parts (plugins, app/ios, Flutter) as this checkout. After
# a full build on GitHub (gh workflow run ios-test.yml) run "tools/ios-quick.sh --base": it takes
# that app as the base and notes its native parts.
#
# Works from any branch (beta): apps-test.json is changed on main through GitHub's API, so the
# branch's commits stay where they are.
#
# IPA_OUT=file IPA_VERSION=2.9.16 IPA_BUILD=28: only builds the app with that version into the file
# (tools/release.sh uses it), nothing is published.
#
# The iPhone SDK: Theos's iPhoneOS16.5.sdk (github.com/theos/sdks) in ~/Library/Developer/vzor-ios,
# with an xcrun there that hands it out for "--sdk iphoneos" (Flutter's objective_c package asks
# xcrun for it when it builds its small native part).
set -euo pipefail
cd "$(dirname "$0")/.."
export HOME=/Users/emil
unset https_proxy http_proxy HTTPS_PROXY HTTP_PROXY all_proxy ALL_PROXY
FLUTTER="${FLUTTER:-$HOME/flutter/bin/flutter}"
D="$HOME/Library/Developer/vzor-ios"
SDK="$D/iPhoneOS16.5.sdk"
REPO=nanomolydev/Vzor
export PATH="$D/bin:$PATH"
# app/ios without AppDelegate.swift and Info.plist: those are built here too (tools/ios-native).
ios_tree() { git ls-tree -r "${1:-HEAD}" app/ios | grep -v -e 'Runner/AppDelegate.swift$' -e 'Runner/Info.plist$' | git hash-object --stdin; }
native() { echo "$(ios_tree) $(git rev-parse HEAD:app/packages) $(git hash-object app/pubspec.lock) $(cat "$HOME/flutter/bin/internal/engine.version" 2>/dev/null)"; }

if [ ! -d "$SDK" ] || [ ! -x "$D/bin/xcrun" ]; then
  echo "No iPhone SDK in $D (see the top of this script)." >&2
  exit 1
fi

if [ "${1:-}" = "--base" ]; then
  rm -f "$D/base.ipa"
  gh release download beta -R "$REPO" -p Vzor-beta-ios.ipa -O "$D/base.ipa"
  native > "$D/base.native"
  echo "base: $(ls -l "$D/base.ipa" | awk '{print $5}') bytes, native parts: $(cat "$D/base.native")"
  exit 0
fi
if [ ! -f "$D/base.ipa" ] || [ "$(cat "$D/base.native" 2>/dev/null)" != "$(native)" ]; then
  echo "Native parts differ from the base app's: a full build on GitHub is needed (gh workflow run ios-test.yml), then --base." >&2
  exit 2
fi
if ! git diff --quiet HEAD -- app/ios app/packages app/pubspec.lock; then
  echo "Uncommitted changes in app/ios, app/packages or app/pubspec.lock: commit them first." >&2
  exit 2
fi

T0=$(date +%s)
OUT=$(mktemp -d /tmp/vzios.XXXXXX)
trap 'rm -rf "$OUT"' EXIT
cd app
# Offline first: pub.dev hangs ~2 min through the VPN.
"$FLUTTER" pub get --offline >/dev/null 2>&1 || "$FLUTTER" pub get >/dev/null
# pub get rewrites these the way this Flutter writes them; keep the checkout as it was.
git checkout -- pubspec.lock macos/Flutter/GeneratedPluginRegistrant.swift linux/flutter windows/flutter 2>/dev/null || true
# What Xcode's "Run Script" (xcode_backend) runs for a release build, as ios-test.yml does.
"$FLUTTER" assemble --no-version-check --output="$OUT/dart/" -dTargetPlatform=ios \
  -dTargetFile=lib/main.dart -dBuildMode=release -dConfiguration=Release -dIosArchs=arm64 \
  -dSdkRoot="$SDK" -dTreeShakeIcons=true -dAction=build \
  -dTrackWidgetCreation=false -dDartObfuscation=false -dXcodeBuildScript=build \
  -dDartDefines="$(printf 'VZOR_BUILD=%s' "$(git log -1 --format='%h %ad' --date=format:%d.%m)" | base64)" \
  release_ios_bundle_flutter_assets 2>&1 | grep -v -e inappwebview -e '^$' -e 'tree-shaken' || true
[ -f "$OUT/dart/App.framework/App" ] && [ -f "$OUT/dart/App.framework/Info.plist" ] || { echo "Dart build failed" >&2; exit 1; }
ver=$(grep -m1 '^version:' pubspec.yaml | sed 's/version: *//; s/+.*//')
cd ..
echo "Dart: $(( $(date +%s) - T0 )) s"

if [ -n "${IPA_OUT:-}" ]; then
  (cd "$OUT" && unzip -q "$D/base.ipa")
  APP="$OUT/Payload/Vzor.app"
  rm -rf "$APP/Frameworks/App.framework"
  ditto "$OUT/dart/App.framework" "$APP/Frameworks/App.framework"
  tools/ios-native/build.sh "$APP"
  plutil -replace CFBundleIdentifier -string com.nanomolydev.vzor "$APP/Info.plist"  # see lib/core/old_id.dart
  plutil -replace CFBundleShortVersionString -string "$IPA_VERSION" "$APP/Info.plist"
  plutil -replace CFBundleVersion -string "$IPA_BUILD" "$APP/Info.plist"
  rm -f "$IPA_OUT"
  (cd "$OUT" && zip -qry "$IPA_OUT" Payload)
  echo "iPhone $IPA_VERSION ($IPA_BUILD): $IPA_OUT, $(( $(date +%s) - T0 )) s"
  exit 0
fi

# Beta builds count from the last release: with pubspec at 2.9.16+28 they are 2.9.16-beta.1
# (build 28.1), 2.9.16-beta.2 (28.2), ... tools/release.sh then releases 2.9.17 (29), and the
# count starts over from it. LiveContainer always sees a higher build than the one installed.
# apps-test.json as it is on main (this branch may be behind it).
gh api "repos/$REPO/contents/apps-test.json?ref=main" -q .content | base64 -d > "$OUT/apps-test.json"
SHA=$(gh api "repos/$REPO/contents/apps-test.json?ref=main" -q .sha)
last=$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['apps'][0]['versions'][0]['buildVersion'])" "$OUT/apps-test.json")
# Never below what this Mac last published (a GitHub build once listed an older number over it).
if [ -f "$D/last.build" ]; then
  last=$(python3 -c "import sys;a,b=sys.argv[1:];k=lambda x:tuple(int(i) for i in x.split('.'));print(max(a,b,key=k))" "$last" "$(cat "$D/last.build")")
fi
cur=$(grep -m1 '^version:' app/pubspec.yaml | sed 's/version: *//')
read -r ver build < <(python3 - "$cur" "$last" <<'PY'
import sys
cur, last = sys.argv[1], sys.argv[2]
v, b = cur.split('+')
p = last.split('.')
n = int(p[1]) + 1 if len(p) == 2 and p[0] == b else 1
print(f'{v}-beta.{n}', f'{b}.{n}')
PY
)
(cd "$OUT" && unzip -q "$D/base.ipa")
APP="$OUT/Payload/Vzor.app"
rm -rf "$APP/Frameworks/App.framework"
ditto "$OUT/dart/App.framework" "$APP/Frameworks/App.framework"
tools/ios-native/build.sh "$APP"
plutil -replace CFBundleIdentifier -string com.nanomolydev.vzor "$APP/Info.plist"  # see lib/core/old_id.dart
plutil -replace CFBundleShortVersionString -string "$ver" "$APP/Info.plist"
plutil -replace CFBundleVersion -string "$build" "$APP/Info.plist"
echo "$build" > "$D/last.build"
(cd "$OUT" && zip -qry Vzor-beta-ios.ipa Payload)
echo "Packed $ver ($build): $(( $(date +%s) - T0 )) s"

msg="$(git log -1 --format=%s | cut -c1-200)"
# Under a name of its own, the old one kept until the list points here: with --clobber a dropped
# upload left the beta without any iPhone file (15.12). A few tries: uploads from here break off.
NAME="Vzor-beta-ios-$build.ipa"
cp "$OUT/Vzor-beta-ios.ipa" "$OUT/$NAME"
ok=0
for try in 1 2 3 4 5; do
  if gh release upload beta -R "$REPO" "$OUT/$NAME" --clobber; then ok=1; break; fi
  echo "upload failed ($try), again" >&2; sleep 10
done
[ $ok = 1 ] || { echo "The upload failed 5 times: the beta stays as it was." >&2; exit 1; }
gh release edit beta -R "$REPO" --prerelease --title "Vzor beta" --notes "Бета-сборки: самые свежие правки. Последняя: iPhone $ver ($build), собрана на Mac, $msg" >/dev/null
NAME="$NAME" SIZE=$(stat -f%z "$OUT/Vzor-beta-ios.ipa") VER="$ver" BUILD="$build" MSG="$msg" F="$OUT/apps-test.json" python3 - <<'PY'
import json, os, datetime
p = os.environ['F']
src = json.load(open(p))
v = src['apps'][0]['versions'][0]
v.update({
    'version': os.environ['VER'],
    'buildVersion': os.environ['BUILD'],
    'date': datetime.date.today().isoformat(),
    'localizedDescription': 'Бета ' + os.environ['VER'] + ' (' + os.environ['BUILD'] + '): ' + os.environ['MSG'],
    'size': int(os.environ['SIZE']),
    'downloadURL': 'https://github.com/nanomolydev/vzor/releases/download/beta/' + os.environ['NAME'],
})
src['apps'][0]['versions'] = [v]
src['apps'][0]['bundleIdentifier'] = 'com.nanomolydev.vzor'  # the app's id from 2.9.18 on
json.dump(src, open(p, 'w'), ensure_ascii=False, indent=2)
open(p, 'a').write('\n')
PY
gh api -X PUT "repos/$REPO/contents/apps-test.json" -f message="apps-test.json: beta $ver ($build) [skip ci]" \
  -f content="$(base64 -i "$OUT/apps-test.json")" -f sha="$SHA" -f branch=main -q .commit.sha >/dev/null
# The older iPhone files go once the list points to the new one.
gh release view beta -R "$REPO" --json assets -q '.assets[].name' | grep '^Vzor-beta-ios.*\.ipa$' | grep -vx "$NAME" \
  | while read -r old; do gh release delete-asset beta "$old" -R "$REPO" -y >/dev/null || true; done
echo "Done: beta $ver ($build) in $(( $(date +%s) - T0 )) s"
