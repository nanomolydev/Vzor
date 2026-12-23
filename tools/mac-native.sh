#!/bin/bash
# The Mac app's native part built on this Mac without Xcode (Command Line Tools are enough): the
# plugins and the Runner are compiled and linked against the frameworks of the installed Vzor.app,
# and its executable is replaced. GitHub's Mac runners can keep a build waiting for a quarter of an
# hour and then give up (23.12). Compiled parts are kept; only what changed is compiled again.
#
# Usage: tools/mac-native.sh OUT     writes the new executable to OUT
#        (tools/mac-quick.sh puts it into the app together with the Dart code)
# The media_kit plugins, the resources, the Info.plist and the app's icon come from the installed app:
# when those change, a full build on GitHub is needed.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
OUT=$1
C="$HOME/.cache/vzor-mac"
APPF=/Applications/Vzor.app/Contents/Frameworks
FL="$HOME/flutter/bin/cache/artifacts/engine/darwin-x64-release/FlutterMacOS.xcframework/macos-arm64_x86_64"
SDK=$(xcrun --sdk macosx --show-sdk-path)
T=arm64-apple-macos12.0
mkdir -p "$C/obj" "$C/mod" "$C/fw"

# WebRTC: the installed app's library with its headers (a few MB out of the 687 MB archive).
if [ ! -f "$C/WebRTC-headers/Headers/WebRTC.h" ] || [ ! -d "$C/swift-collections/Sources" ]; then
  echo "$C needs WebRTC-headers (Headers and Modules of the macOS framework, version as in the plugin's Package.swift) and swift-collections 1.2.1" >&2
  exit 1
fi
if [ ! -f "$C/fw/WebRTC.framework/Headers/WebRTC.h" ]; then
  mkdir -p "$C/fw/WebRTC.framework"
  cp -R "$C/WebRTC-headers/Headers" "$C/WebRTC-headers/Modules" "$C/fw/WebRTC.framework/"
fi
rm -f "$C/fw/WebRTC.framework/WebRTC"
ln -s "$APPF/WebRTC.framework/WebRTC" "$C/fw/WebRTC.framework/WebRTC"

F=(-F "$FL" -F "$C/fw")
key() { { cat "$0" "$C/obj/OrderedCollections.key" 2>/dev/null; swiftc --version 2>/dev/null; cat "$@"; } | shasum | cut -d' ' -f1; }
fresh() { [ -f "$C/obj/$1.o" ] && [ "$(cat "$C/obj/$1.key" 2>/dev/null)" = "$2" ]; }

# swift NAME DIR [flags]: every .swift file of DIR as the module NAME.
swift_mod() {
  local n=$1 d=$2 files=() k; shift 2
  while IFS= read -r f; do files+=("$f"); done < <(find "$d" -name '*.swift' ! -name Package.swift ! -path '*/Tests/*' | sort)
  k=$(key "${files[@]}")
  fresh "$n" "$k" && return 0
  echo "  compiling $n (${#files[@]} files)"
  swiftc -target $T -sdk "$SDK" -O -wmo -parse-as-library -swift-version 5 -suppress-warnings \
    -module-name "$n" -emit-module -emit-module-path "$C/mod/$n.swiftmodule" -emit-object -o "$C/obj/$n.o" \
    "${F[@]}" -I "$C/mod" "$@" "${files[@]}"
  echo "$k" > "$C/obj/$n.key"
}

# objc NAME DIR [flags]: every .m and .c file of DIR, one object each.
objc_dir() {
  local n=$1 d=$2 h f o k; shift 2
  h=$(find "$d" -name '*.h' -o -name '*.inc' | sort | xargs cat | shasum | cut -d' ' -f1)
  mkdir -p "$C/obj/$n"
  : > "$C/obj/$n.list"
  while IFS= read -r f; do
    o="$C/obj/$n/$(echo "${f#"$d"/}" | tr '/' '_').o"
    echo "$o" >> "$C/obj/$n.list"
    k=$( { echo "$h $*"; cat "$f"; } | shasum | cut -d' ' -f1)
    [ -f "$o" ] && [ "$(cat "$o.key" 2>/dev/null)" = "$k" ] && continue
    echo "  compiling ${f##*/}"
    local arc=(); case "$f" in *.m) arc=(-fobjc-arc -fmodules -fmodules-cache-path="$C/modcache") ;; esac
    clang -target $T -isysroot "$SDK" -O2 -w -DNDEBUG -DSWIFT_PACKAGE=1 ${arc[@]+"${arc[@]}"} "${F[@]}" "$@" -c "$f" -o "$o"
    echo "$k" > "$o.key"
  done < <(find "$d" \( -name '*.m' -o -name '*.c' \) | sort)
}

plug() { python3 -I -c "
import json,sys
for p in json.load(open('$ROOT/app/.flutter-plugins-dependencies'))['plugins']['macos']:
    if p['name']==sys.argv[1]: print(p['path'].rstrip('/'))" "$1"; }

SC="$C/swift-collections/Sources"
swift_mod InternalCollectionsUtilities "$SC/InternalCollectionsUtilities"
swift_mod OrderedCollections "$SC/OrderedCollections"
# "Collections" of the package is all of its parts under one name; only the ordered set is used.
mkdir -p "$C/shim"
echo '@_exported import OrderedCollections' > "$C/shim/Collections.swift"
swift_mod Collections "$C/shim"
for p in app_links file_picker_darwin screen_retriever_macos share_plus shared_preferences_foundation url_launcher_macos wakelock_plus window_manager flutter_inappwebview_macos; do
  r=$(plug $p); d=
  for s in macos darwin; do [ -d "$r/$s/$p" ] && d="$r/$s/$p"; done
  [ -n "$d" ] || { echo "$p: no sources" >&2; exit 1; }
  swift_mod "$p" "$d" -DSWIFT_PACKAGE
done
W="$(plug flutter_webrtc)/macos/flutter_webrtc/Sources/flutter_webrtc"
objc_dir flutter_webrtc "$W" -I "$W/include" -I "$W/include/flutter_webrtc" -I "$W/vzor_rnnoise/include" -I "$W/vzor_rnnoise/src" -I "$W/vzor_rnnoise/vzor"
I="$(plug package_info_plus)/macos/package_info_plus/Sources/package_info_plus"
objc_dir package_info_plus "$I" -I "$I/include" -I "$I/include/package_info_plus"

# The Runner. The two media_kit plugins are the installed app's frameworks and are found by name,
# the two Objective-C plugins through a bridging header.
G="$C/runner"
rm -rf "$G"; mkdir -p "$G"
sed -E -e '/^import (flutter_webrtc|package_info_plus|media_kit_libs_macos_video|media_kit_video)$/d' \
  -e 's/^  (MediaKitLibsMacosVideoPlugin)\.register/  (NSClassFromString("media_kit_libs_macos_video.\1") as! FlutterPlugin.Type).register/' \
  -e 's/^  (MediaKitVideoPlugin)\.register/  (NSClassFromString("media_kit_video.\1") as! FlutterPlugin.Type).register/' \
  app/macos/Flutter/GeneratedPluginRegistrant.swift > "$G/GeneratedPluginRegistrant.swift"
cp app/macos/Runner/*.swift "$G/"
cat > "$G/bridge.h" <<'H'
#import <FlutterMacOS/FlutterMacOS.h>
@interface FlutterWebRTCPlugin : NSObject <FlutterPlugin>
@end
@interface FPPPackageInfoPlusPlugin : NSObject <FlutterPlugin>
@end
H
swiftc -target $T -sdk "$SDK" -O -wmo -parse-as-library -swift-version 5 -suppress-warnings -module-name Vzor \
  -import-objc-header "$G/bridge.h" "${F[@]}" -I "$C/mod" -emit-object -o "$G/Runner.o" "$G"/*.swift

objs=()
for f in "$C"/obj/*.o; do objs+=("$f"); done
for l in flutter_webrtc package_info_plus; do while IFS= read -r o; do objs+=("$o"); done < "$C/obj/$l.list"; done
need=()
for f in media_kit_libs_macos_video media_kit_video Ass Avcodec Avfilter Avformat Avutil Dav1d Freetype Fribidi Harfbuzz Mbedcrypto Mbedtls Mbedx509 Mpv Png16 Swresample Swscale Uchardet Xml2; do
  need+=(-Xlinker -needed_framework -Xlinker "$f")
done
swiftc -target $T -sdk "$SDK" -O -emit-executable -o "$OUT" "$G/Runner.o" "${objs[@]}" "${F[@]}" -F "$APPF" \
  -framework FlutterMacOS -framework WebRTC "${need[@]}" -Xlinker -weak_framework -Xlinker ScreenCaptureKit \
  -Xlinker -ObjC -Xlinker -dead_strip -Xlinker -rpath -Xlinker /usr/lib/swift \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks -Xlinker -rpath -Xlinker @loader_path/Frameworks
echo "  native part: $(ls -la "$OUT" | awk '{print $5}') bytes"
