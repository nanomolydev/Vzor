#!/bin/bash
# The app's own native code (app/ios/Runner/AppDelegate.swift: picture in picture...) built
# without Xcode and put into an already built app (tools/ios-quick.sh, after the Dart part):
#   tools/ios-native/build.sh <Payload/Vzor.app>
# The plugins are inside the base app's Runner (a full build on GitHub made them); our code goes
# beside it as VzorNative.framework, which Runner is made to load (patch_load.py), and which
# attaches its channels when the Flutter screen is up (Boot.swift). Info.plist keys of ours too.
set -euo pipefail
APP="$1"
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$HERE/../.."
D="$HOME/Library/Developer/vzor-ios"
SDK="$D/iPhoneOS16.5.sdk"
FW="$HOME/flutter/bin/cache/artifacts/engine/ios/Flutter.xcframework/ios-arm64"
SWIFTC=/Library/Developer/CommandLineTools/usr/bin/swiftc
T=$(mktemp -d /tmp/vznative.XXXXXX)
trap 'rm -rf "$T"' EXIT
# The classes of AppDelegate.swift after its AppDelegate (the same code a full build has).
{ echo "import AVFoundation"; echo "import AVKit"; echo "import Flutter"; echo "import UIKit"
  sed -n '/^\/\/\/ Picture in picture on the iPhone/,$p' "$ROOT/app/ios/Runner/AppDelegate.swift"; } > "$T/Native.swift"
xcrun clang -c -arch arm64 -isysroot "$SDK" -miphoneos-version-min=15.0 "$HERE/boot.c" -o "$T/boot.o"
"$SWIFTC" -emit-library -parse-as-library -O -runtime-compatibility-version none -module-name VzorNative \
  -target arm64-apple-ios15.0 -sdk "$SDK" -F "$FW" -framework Flutter -module-cache-path "$T/mc" \
  "$HERE/Boot.swift" "$T/Native.swift" "$T/boot.o" \
  -Xlinker -install_name -Xlinker @rpath/VzorNative.framework/VzorNative -o "$T/VzorNative" 2>&1 \
  | grep -v -e CoreAudioTypes -e 'search path' || true
[ -f "$T/VzorNative" ] || { echo "VzorNative build failed" >&2; exit 1; }
rm -rf "$APP/Frameworks/VzorNative.framework"
mkdir -p "$APP/Frameworks/VzorNative.framework"
cp "$T/VzorNative" "$APP/Frameworks/VzorNative.framework/VzorNative"
cp "$HERE/Info.plist" "$APP/Frameworks/VzorNative.framework/Info.plist"
python3 "$HERE/patch_load.py" "$APP/Runner" @rpath/VzorNative.framework/VzorNative
# The torrent engine (app/native/torrent/build-ios.sh), when built on this Mac.
LIBT="$ROOT/app/native/torrent/out/ios/libvzortorrent.dylib"
if [ -f "$LIBT" ]; then
  cp "$LIBT" "$APP/Frameworks/libvzortorrent.dylib"
  echo "native: libvzortorrent $(stat -f%z "$LIBT") bytes"
else
  echo "native: no torrent engine for the iPhone (app/native/torrent/build-ios.sh)" >&2
fi
# Local links (the app's own media proxy) for Apple's player.
plutil -replace NSAppTransportSecurity -json '{"NSAllowsLocalNetworking":true,"NSAllowsArbitraryLoadsForMedia":true}' "$APP/Info.plist"
echo "native: VzorNative $(stat -f%z "$APP/Frameworks/VzorNative.framework/VzorNative") bytes"
