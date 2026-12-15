#!/bin/bash
# Android: the APK for both processors ($1) into $2 as Vzor-android-universal.apk, and cut from it
# one per processor (Vzor-android-arm64.apk, Vzor-android-armv7.apk): the other processor's native
# libraries taken out, then aligned and signed again with the same key (the build's debug key, as
# the release is signed). The app's own code is the very same file in each, so Shorebird's patches
# apply to all three.
set -euo pipefail
src=$1; out=$2
mkdir -p "$out"
BT=$(ls -d "$ANDROID_HOME"/build-tools/* | sort -V | tail -1)
# The key the release was signed with: Vzor's own (VZOR_KEYSTORE), else the build's debug key.
if [ -n "${VZOR_KEYSTORE:-}" ] && [ -f "$VZOR_KEYSTORE" ]; then
  SIGN=(--ks "$VZOR_KEYSTORE" --ks-type PKCS12 --ks-pass env:VZOR_KEYSTORE_PASSWORD --key-pass env:VZOR_KEYSTORE_PASSWORD --ks-key-alias vzor)
else
  SIGN=(--ks "$HOME/.android/debug.keystore" --ks-pass pass:android --key-pass pass:android --ks-key-alias androiddebugkey)
fi
cp "$src" "$out/Vzor-android-universal.apk"
cut() {  # cut <abi to drop> <name>
  local t; t=$(mktemp -d)
  cp "$src" "$t/in.apk"
  zip -q -d "$t/in.apk" "lib/$1/*" "META-INF/*.SF" "META-INF/*.RSA" "META-INF/*.MF" >/dev/null || true
  "$BT/zipalign" -p -f 4 "$t/in.apk" "$t/aligned.apk"
  "$BT/apksigner" sign "${SIGN[@]}" --out "$out/$2" "$t/aligned.apk"
  "$BT/apksigner" verify "$out/$2"
  rm -rf "$t"
}
cut armeabi-v7a Vzor-android-arm64.apk
cut arm64-v8a Vzor-android-armv7.apk
ls -la "$out"
"$BT/apksigner" verify --print-certs "$out/Vzor-android-arm64.apk" | grep -i "certificate dn" | head -1
unzip -l "$out/Vzor-android-arm64.apk" | grep -c 'lib/arm64-v8a/' || true
