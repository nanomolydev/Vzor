#!/bin/bash
# Quick Mac build on this Mac, no Xcode needed (Command Line Tools and ~/flutter are enough): only
# the Dart code is compiled (about half a minute) and put into the installed Vzor.app, which is then
# signed again with its own rights and started.
#
# Changed plugin or Runner code is compiled here too (tools/mac-native.sh). Other plugin versions, a new
# Flutter or resources need a full build on GitHub (gh workflow run mac-test.yml): install that, then
# run "tools/mac-quick.sh --mark" to note its native parts.
set -euo pipefail
cd "$(dirname "$0")/.."
FLUTTER="${FLUTTER:-$HOME/flutter/bin/flutter}"
MARK="$HOME/.vzor-native"
APP=/Applications/Vzor.app
# app/packages too: the plugins' own native code (flutter_webrtc's noise removal) is built into the app.
native() { echo "$(git rev-parse HEAD:app/macos) $(git rev-parse HEAD:app/packages) $(git hash-object app/pubspec.lock) $(cat "$HOME/flutter/bin/internal/engine.version" 2>/dev/null)"; }

if [ "${1:-}" = "--mark" ]; then native > "$MARK"; echo "marked: $(cat "$MARK")"; exit 0; fi
# Same: only the Dart code. Changed plugins or Runner code: the native part is built here too
# (tools/mac-native.sh, under a minute, seconds when one file changed). Other plugin versions, another
# Flutter, resources or the Info.plist: a full build on GitHub.
BUILD_NATIVE=
read -r m0 p0 l0 e0 < <(cat "$MARK" 2>/dev/null || echo "- - - -") || true
read -r m1 p1 l1 e1 <<< "$(native)"
if [ "$m0 $p0 $l0 $e0" != "$m1 $p1 $l1 $e1" ]; then
  if [ "$l0 $e0" != "$l1 $e1" ] || ! git cat-file -e "$m0" 2>/dev/null ||
    git diff --name-only "$m0" "$m1" | grep -qvE '^(Runner/[A-Za-z]+\.swift|Flutter/GeneratedPluginRegistrant\.swift)$'; then
    echo "The installed app's plugins, Flutter or resources differ: a full build on GitHub is needed (then --mark)." >&2
    exit 2
  fi
  BUILD_NATIVE=1
fi
if ! git diff --quiet HEAD -- app/macos app/packages app/pubspec.lock; then
  echo "Uncommitted changes in app/macos, app/packages or app/pubspec.lock: they need a full build." >&2
  exit 2
fi

T0=$(date +%s)
step() { echo "  $1: $(( $(date +%s) - T0 ))s"; }
if [ -n "$BUILD_NATIVE" ]; then
  # Before the app is closed: it goes on playing meanwhile.
  bash tools/mac-native.sh "$HOME/.cache/vzor-mac/Vzor"
  step "native part"
fi
# The app is closed first: it is started again anyway, and on this Mac's 4 GB the Dart compiler
# next to a playing Vzor goes to swap (2.5 min instead of half a minute).
# A busy app (playing) may not answer "quit": macOS waits 2 min for it by default.
osascript -e 'with timeout of 5 seconds' -e 'tell application "Vzor" to quit' -e 'end timeout' 2>/dev/null || true
for _ in 1 2 3 4 5 6; do pgrep -x Vzor >/dev/null || break; sleep 0.5; done
pkill -x Vzor 2>/dev/null || true
step closed
OUT=$(mktemp -d /tmp/vzdart.XXXXXX)
cd app
"$FLUTTER" pub get --offline >/dev/null 2>&1 || "$FLUTTER" pub get >/dev/null
step "pub get"
SDK=$(xcrun --sdk macosx --show-sdk-path)
step sdk
# pub get rewrites these the way this Flutter writes them (order, test_api); keep the checkout as it was.
git checkout -- pubspec.lock macos/Flutter/GeneratedPluginRegistrant.swift linux/flutter windows/flutter 2>/dev/null || true
# What Xcode's "Flutter Assemble" phase runs for a release build.
"$FLUTTER" assemble --no-version-check --output="$OUT/" -dTargetPlatform=darwin \
  -dTargetFile=lib/main.dart -dBuildMode=release -dConfiguration=Release -dDarwinArchs=arm64 \
  -dSdkRoot="$SDK" -dTreeShakeIcons=true -dAction=build \
  -dDartDefines="$(printf 'VZOR_BUILD=%s' "$(git log -1 --format='%h %ad' --date=format:%d.%m)" | base64)" \
  release_macos_bundle_flutter_assets 2>&1 | grep -v -e inappwebview -e '^$' -e 'tree-shaken' || true
[ -f "$OUT/App.framework/Versions/A/App" ] || { echo "Dart build failed" >&2; exit 1; }
cd ..
step dart

NEW="$OUT/Vzor.app"
ditto "$APP" "$NEW"
codesign -d --entitlements - --xml "$NEW" > "$OUT/entitlements.plist" 2>/dev/null
plutil -p "$OUT/entitlements.plist" | grep -q app-sandbox || { echo "installed app has no sandbox rights" >&2; exit 1; }
# The app's id from 2.9.18 on, and its right to move the old id's data over (lib/core/old_id.dart);
# the same as the Xcode project now says, for an installed app built before.
plutil -replace CFBundleIdentifier -string com.nanomolydev.vzor "$NEW/Contents/Info.plist"
plutil -replace 'com\.apple\.security\.temporary-exception\.files\.home-relative-path\.read-write' \
  -json '["/Library/Containers/com.kinogo.kinogo/"]' "$OUT/entitlements.plist"
[ -z "$BUILD_NATIVE" ] || cp "$HOME/.cache/vzor-mac/Vzor" "$NEW/Contents/MacOS/Vzor"
# The executable keeps its build id: macOS ties the right to reach the local network to it.
# VZOR_UUID_FROM: another executable to take the id from.
python3 -I tools/mac-uuid.py "${VZOR_UUID_FROM:-$APP/Contents/MacOS/Vzor}" "$NEW/Contents/MacOS/Vzor"
rm -rf "$NEW/Contents/Frameworks/App.framework"
ditto "$OUT/App.framework" "$NEW/Contents/Frameworks/App.framework"
# Signed again as Xcode does (ad hoc), with the app's rights: without its sandbox it would look for
# its data in another folder.
codesign --force --sign - "$NEW/Contents/Frameworks/App.framework" 2>/dev/null
# The torrent engine (app/native/torrent/build-macos.sh), when built: next to the app's frameworks.
LIBT=app/native/torrent/out/macos/libvzortorrent.dylib
if [ -f "$LIBT" ]; then
  cp "$LIBT" "$NEW/Contents/Frameworks/libvzortorrent.dylib"
  codesign --force --sign - "$NEW/Contents/Frameworks/libvzortorrent.dylib" 2>/dev/null
fi
codesign --force --sign - --entitlements "$OUT/entitlements.plist" "$NEW" 2>/dev/null
codesign --verify --deep --strict "$NEW"
step signed

rm -rf /tmp/Vzor-old.app
mv "$APP" /tmp/Vzor-old.app
ditto "$NEW" "$APP"
rm -rf "$OUT"
[ -z "$BUILD_NATIVE" ] || native > "$MARK"
# The app gets the environment of whoever starts it: a proxy set in this shell (an agent's sandbox
# one answers "500 Unable to connect" to most video servers) broke CCDN and KINOGO here.
env -u https_proxy -u http_proxy -u HTTPS_PROXY -u HTTP_PROXY -u all_proxy -u ALL_PROXY \
  -u no_proxy -u NO_PROXY -u NODE_USE_ENV_PROXY open -a "$APP"
echo "Installed and started in $(( $(date +%s) - T0 ))s ($(git log --oneline -1 | cut -c1-70))"
