#!/bin/bash
# Quick iPhone test build on this Mac, no Xcode (Command Line Tools, ~/flutter and Theos's iPhone
# SDK are enough): only the Dart code is compiled (about 20 s) and put into the last iPhone test
# app, which then goes to the "ios-test" pre-release and apps-test.json, as ios-test.yml does.
#
# The last app must have the same native parts (plugins, app/ios, Flutter) as this checkout. After
# a full build on GitHub (gh workflow run ios-test.yml) run "tools/ios-quick.sh --base": it takes
# that app as the base and notes its native parts.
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
native() { echo "$(git rev-parse HEAD:app/ios) $(git rev-parse HEAD:app/packages) $(git hash-object app/pubspec.lock) $(cat "$HOME/flutter/bin/internal/engine.version" 2>/dev/null)"; }

if [ ! -d "$SDK" ] || [ ! -x "$D/bin/xcrun" ]; then
  echo "No iPhone SDK in $D (see the top of this script)." >&2
  exit 1
fi

if [ "${1:-}" = "--base" ]; then
  rm -f "$D/base.ipa"
  gh release download ios-test -R "$REPO" -p Vzor-ios-test.ipa -O "$D/base.ipa"
  native > "$D/base.native"
  echo "base: $(ls -l "$D/base.ipa" | awk '{print $5}') bytes, native parts: $(cat "$D/base.native")"
  exit 0
fi
if [ ! -f "$D/base.ipa" ] || [ "$(cat "$D/base.native" 2>/dev/null)" != "$(native)" ]; then
  echo "Native parts differ from the base app's: a full build on GitHub is needed (gh workflow run ios-test.yml), then --base." >&2
  exit 2
fi
if ! git diff --quiet HEAD -- app/ios app/packages app/pubspec.lock; then
  echo "Uncommitted changes in app/ios, app/packages or app/pubspec.lock: they need a full build." >&2
  exit 2
fi

T0=$(date +%s)
OUT=$(mktemp -d /tmp/vzios.XXXXXX)
trap 'rm -rf "$OUT"' EXIT
cd app
"$FLUTTER" pub get >/dev/null
# pub get rewrites these the way this Flutter writes them; keep the checkout as it was.
git checkout -- pubspec.lock macos/Flutter/GeneratedPluginRegistrant.swift linux/flutter windows/flutter 2>/dev/null || true
# What Xcode's "Run Script" (xcode_backend) runs for a release build, as ios-test.yml does.
"$FLUTTER" assemble --no-version-check --output="$OUT/dart/" -dTargetPlatform=ios \
  -dTargetFile=lib/main.dart -dBuildMode=release -dConfiguration=Release -dIosArchs=arm64 \
  -dSdkRoot="$SDK" -dTreeShakeIcons=true -dAction=build \
  -dTrackWidgetCreation=false -dDartObfuscation=false -dXcodeBuildScript=build \
  release_ios_bundle_flutter_assets 2>&1 | grep -v -e inappwebview -e '^$' -e 'tree-shaken' || true
[ -f "$OUT/dart/App.framework/App" ] && [ -f "$OUT/dart/App.framework/Info.plist" ] || { echo "Dart build failed" >&2; exit 1; }
ver=$(grep -m1 '^version:' pubspec.yaml | sed 's/version: *//; s/+.*//')
cd ..
echo "Dart: $(( $(date +%s) - T0 )) s"

# A build number above the last test build's ("27.9" → "27.9.1" → "27.9.2"; the next one from
# GitHub, 27.10, is above them all), so LiveContainer installs it over the one there.
last=$(python3 -c "import json;print(json.load(open('apps-test.json'))['apps'][0]['versions'][0]['buildVersion'])")
build=$(python3 - "$last" <<'PY'
import sys
p = sys.argv[1].split('.')
print('.'.join(p[:2] + [str(int(p[2]) + 1)]) if len(p) > 2 else sys.argv[1] + '.1')
PY
)
(cd "$OUT" && unzip -q "$D/base.ipa")
APP="$OUT/Payload/Vzor.app"
rm -rf "$APP/Frameworks/App.framework"
ditto "$OUT/dart/App.framework" "$APP/Frameworks/App.framework"
plutil -replace CFBundleVersion -string "$build" "$APP/Info.plist"
(cd "$OUT" && zip -qry Vzor-ios-test.ipa Payload)
echo "Packed $build: $(( $(date +%s) - T0 )) s"

msg="$(git log -1 --format=%s | cut -c1-200)"
gh release upload ios-test -R "$REPO" "$OUT/Vzor-ios-test.ipa" --clobber
gh release edit ios-test -R "$REPO" --prerelease --title "Vzor $ver test $build" --notes "Тестовая сборка $build (собрана на Mac): $msg" >/dev/null
SIZE=$(stat -f%z "$OUT/Vzor-ios-test.ipa") VER="$ver" BUILD="$build" MSG="$msg" python3 - <<'PY'
import json, os, datetime
src = json.load(open('apps-test.json'))
v = src['apps'][0]['versions'][0]
v.update({
    'version': os.environ['VER'],
    'buildVersion': os.environ['BUILD'],
    'date': datetime.date.today().isoformat(),
    'localizedDescription': 'Тестовая сборка ' + os.environ['BUILD'] + ': ' + os.environ['MSG'],
    'size': int(os.environ['SIZE']),
})
src['apps'][0]['versions'] = [v]
json.dump(src, open('apps-test.json', 'w'), ensure_ascii=False, indent=2)
open('apps-test.json', 'a').write('\n')
PY
git add apps-test.json
git commit -q -m "apps-test.json: test build $build (Mac) [skip ci]"
git pull -q --rebase origin main && git push -q origin HEAD:main 2>&1 | grep -v -e moved -e Vzor.git || true
echo "Done: test build $build in $(( $(date +%s) - T0 )) s"
