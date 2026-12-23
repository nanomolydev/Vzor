#!/bin/bash
# Quick Android build on this Mac (about a minute, no Android Studio): only the Dart code is
# compiled, put into the last full test build's APK in place of its libapp.so, signed again with
# Vzor's key and installed over adb.
#
# When only the voice cleaning in C changed (VOICE below), GitHub builds just that library (under a
# minute; the commit must be pushed) and it goes into the APK too. Other native parts (app/android,
# app/packages, app/pubspec.lock) must be the same as in the full build; when they changed, build it fully on GitHub (gh workflow run android-test.yml), then
# "tools/android-quick.sh --base" takes the new beta APK as the base.
#
# Tools in ~/.cache/vzor-android (VZOR_ANDROID_TOOLS): jre/ (a Java runtime for apksigner),
# android-15/ (Android build-tools: zipalign, apksigner), sdk/ (a minimal Android SDK folder: Flutter
# wants one for its build hooks), and the Android parts of Flutter (flutter precache --android).
# The phone: VZOR_ADB, the adb command with its device (e.g. "adb -s 172.20.10.2:34325"); without
# it the APK is only built and its path said.
set -euo pipefail
cd "$(dirname "$0")/.."
FLUTTER="${FLUTTER:-$HOME/flutter/bin/flutter}"
T="${VZOR_ANDROID_TOOLS:-$HOME/.cache/vzor-android}"
BT="$T/android-15"
BASE="$T/base-arm64.apk"
KS="$HOME/.config/vzor/android-release.p12"
export JAVA_HOME="$T/jre/Contents/Home" ANDROID_HOME="$T/sdk" ANDROID_SDK_ROOT="$T/sdk"
export PATH="$JAVA_HOME/bin:$PATH"
U=(env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY -u all_proxy -u ALL_PROXY)
native() { echo "$(git rev-parse "$1:app/android") $(git rev-parse "$1:app/packages") $(git rev-parse "$1:app/pubspec.lock")"; }

if [ "${1:-}" = "--base" ]; then
  "${U[@]}" curl -sfL -o "$BASE.new" https://github.com/nanomolydev/Vzor/releases/download/beta/Vzor-beta-android-arm64.apk
  mv "$BASE.new" "$BASE"
  # The build it is (VZOR_BUILD, "1a2b3c4 20.12"), from its own code.
  c=$(unzip -p "$BASE" lib/arm64-v8a/libapp.so | LC_ALL=C grep -aoE '[0-9a-f]{7} [0-9]{2}\.[0-9]{2}' | head -1 | cut -d' ' -f1)
  [ -n "$c" ] || { echo "the base APK doesn't say its build" >&2; exit 1; }
  git cat-file -e "$c^{commit}" 2>/dev/null || { echo "commit $c is not here (git fetch?)" >&2; exit 1; }
  echo "$c" > "$T/base.commit"
  echo "base: $c ($(git log --oneline -1 "$c" | cut -c1-60))"
  exit 0
fi
[ -f "$BASE" ] && [ -f "$T/base.commit" ] || { echo "no base APK: run tools/android-quick.sh --base" >&2; exit 2; }
B0=$(cat "$T/base.commit")
VOICE='^app/packages/flutter_webrtc/((third_party|android/src/main/cpp|ios|macos|common/darwin)/|android/CMakeLists\.txt$)'
SO=
if [ "$(native "$B0")" != "$(native HEAD)" ] &&
  ! git diff --name-only "$B0" HEAD -- app/android app/packages app/pubspec.lock | grep -qvE "$VOICE"; then
  P=app/packages/flutter_webrtc
  SO="$T/voice-$( (git rev-parse HEAD:$P/third_party HEAD:$P/android) | md5 -q).so"
elif [ "$(native "$B0")" != "$(native HEAD)" ]; then
  echo "Native parts differ from the base APK's: a full build on GitHub is needed (then --base)." >&2
  exit 2
fi
if ! git diff --quiet HEAD -- app/android app/packages app/pubspec.lock; then
  echo "Uncommitted changes in app/android, app/packages or app/pubspec.lock: they need a full build." >&2
  exit 2
fi

T0=$(date +%s)
step() { echo "  $1: $(( $(date +%s) - T0 ))s"; }
W=$(mktemp -d /tmp/vzandroid.XXXXXX)
trap 'rm -rf "$W"' EXIT
VJ=
if [ -n "$SO" ] && [ ! -f "$SO" ]; then
  # Built while the Dart code compiles.
  (
    R=nanomolydev/Vzor C=$(git rev-parse HEAD)
    "${U[@]}" gh workflow run android-test.yml -R $R --ref refs/heads/beta -f ref="$C" -f voice=true >/dev/null
    sleep 4
    ID=$("${U[@]}" gh run list -R $R --workflow android-test.yml -L 1 --json databaseId --jq '.[0].databaseId')
    for _ in $(seq 1 60); do
      X=$("${U[@]}" gh run view "$ID" -R $R --json status,conclusion --jq '.status+" "+.conclusion' || true)
      case "$X" in completed*) break ;; esac
      sleep 3
    done
    [ "$X" = "completed success" ] || { echo "the voice library was not built: run $ID, $X" >&2; exit 1; }
    "${U[@]}" gh run download "$ID" -R $R -n voice -D "$W/voice"
    mv "$W/voice/libvzor_denoise.so" "$SO"
  ) &
  VJ=$!
fi
cd app
"$FLUTTER" pub get --offline >/dev/null 2>&1 || "$FLUTTER" pub get >/dev/null
# pub get rewrites these the way this Flutter writes them; keep the checkout as it was.
git checkout -- pubspec.lock macos/Flutter/GeneratedPluginRegistrant.swift linux/flutter windows/flutter 2>/dev/null || true
# What Gradle's Flutter step runs for a release APK's arm64 code.
"$FLUTTER" assemble --no-version-check --output="$W/out/" -dTargetFile=lib/main.dart \
  -dTargetPlatform=android -dBuildMode=release -dTrackWidgetCreation=false -dTreeShakeIcons=true \
  -dAndroidArchs=android-arm64 -dMinSdkVersion=24 \
  -dDartDefines="$(printf 'VZOR_BUILD=%s' "$(git log -1 --format='%h %ad' --date=format:%d.%m)" | base64)" \
  android_aot_bundle_release_android-arm64 2>&1 | grep -v -e inappwebview -e '^$' -e 'tree-shaken' || true
cd ..
[ -f "$W/out/arm64-v8a/app.so" ] || { echo "Dart build failed" >&2; exit 1; }
step dart
if [ -n "$VJ" ]; then wait "$VJ"; step "voice library"; fi

cp "$BASE" "$W/in.apk"
mkdir -p "$W/lib/arm64-v8a"
cp "$W/out/arm64-v8a/app.so" "$W/lib/arm64-v8a/libapp.so"
(
  cd "$W"
  zip -q -d in.apk "META-INF/*.SF" "META-INF/*.RSA" "META-INF/*.MF" >/dev/null 2>&1 || true
  # Stored, not compressed: Android maps it from the APK as it is.
  zip -q -0 in.apk lib/arm64-v8a/libapp.so
  if [ -n "$SO" ]; then
    cp "$SO" lib/arm64-v8a/libvzor_denoise.so
    zip -q -0 in.apk lib/arm64-v8a/libvzor_denoise.so
  fi
)
"$BT/zipalign" -p -f 4 "$W/in.apk" "$W/aligned.apk"
VZOR_KEYSTORE_PASSWORD="$(cat "$HOME/.config/vzor/android-release.password")" "$BT/apksigner" sign \
  --ks "$KS" --ks-type PKCS12 --ks-pass env:VZOR_KEYSTORE_PASSWORD --key-pass env:VZOR_KEYSTORE_PASSWORD \
  --ks-key-alias vzor --out "$W/Vzor-quick.apk" "$W/aligned.apk"
"$BT/apksigner" verify "$W/Vzor-quick.apk"
OUTAPK="$T/Vzor-quick-arm64.apk"
mv "$W/Vzor-quick.apk" "$OUTAPK"
step signed

if [ -n "${VZOR_ADB:-}" ]; then
  $VZOR_ADB install -r "$OUTAPK" | tail -1
  $VZOR_ADB shell am start -n com.nanomolydev.vzor/.MainActivity >/dev/null
  echo "Installed and started in $(( $(date +%s) - T0 ))s ($(git log --oneline -1 | cut -c1-70))"
else
  echo "Built in $(( $(date +%s) - T0 ))s: $OUTAPK"
fi
