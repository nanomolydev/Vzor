#!/bin/bash
# Android: the APK for both processors ($1) into $2 as Vzor-android-universal.apk (x86 left out), and
# cut from it one per processor (Vzor-android-arm64.apk, Vzor-android-armv7.apk): the other processor's native
# libraries taken out, then aligned and signed again with the same key (the build's debug key, as
# the release is signed). The app's own code is the very same file in each, so Shorebird's patches
# apply to all of them.
# Vzor-android-tv.apk: armv7 (every TV and box runs it) without the voice call's libraries, some 15 MB
# less: the app sees they are missing and hides the voice (Voice.available).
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
# x86 goes from all of them: --target-platform leaves out only Flutter's own x86 libraries, the
# plugins (mpv, WebRTC...) brought theirs anyway, 33 MB that no phone or TV uses (2.9.19's test).
cut() {  # cut <name> <abi, or abi/library, to drop>...
  local t name=$1; shift; t=$(mktemp -d)
  cp "$src" "$t/in.apk"
  local pats=()
  for a in x86 x86_64 "$@"; do case $a in */*) pats+=("lib/$a") ;; *) pats+=("lib/$a/*") ;; esac; done
  zip -q -d "$t/in.apk" "${pats[@]}" "META-INF/*.SF" "META-INF/*.RSA" "META-INF/*.MF" >/dev/null || true
  "$BT/zipalign" -p -f 4 "$t/in.apk" "$t/aligned.apk"
  "$BT/apksigner" sign "${SIGN[@]}" --out "$out/$name" "$t/aligned.apk"
  "$BT/apksigner" verify "$out/$name"
  rm -f "$out/$name.idsig"
  rm -rf "$t"
}
cut Vzor-android-universal.apk
cut Vzor-android-arm64.apk armeabi-v7a
cut Vzor-android-armv7.apk arm64-v8a
cut Vzor-android-tv.apk arm64-v8a armeabi-v7a/libjingle_peerconnection_so.so armeabi-v7a/libvzor_denoise.so
ls -la "$out"
"$BT/apksigner" verify --print-certs "$out/Vzor-android-arm64.apk" | grep -i "certificate dn" | head -1
unzip -l "$out/Vzor-android-arm64.apk" | grep -c 'lib/arm64-v8a/' || true
