#!/bin/bash
# Packs the Linux build (run in app/ after `flutter build linux` or `shorebird release linux`) into
# Vzor-linux-x86_64.AppImage and Vzor-linux-x64.tar.gz in the folder given ($1).
#
# Both carry mpv and its libraries, so they start without anything installed. The desktop's own
# GTK, graphics and sound stay in use (they must match the system). libva goes in too: not every
# system has its Wayland part. vzor-web, the browser for the site, never gets copies of libraries:
# WebKitGTK must come from the system.
#
# REPACK=1: AppDir is left from an earlier run with the same native parts (linux-test.yml puts the
# new Dart code into it), so only the AppImage and the archive are made again.
set -euo pipefail
out=$(realpath "$1")
export APPIMAGE_EXTRACT_AND_RUN=1
repack=${REPACK:-0}

base=https://github.com/linuxdeploy/linuxdeploy/releases/download/continuous
[ -x /tmp/linuxdeploy ] || curl -fsSL -o /tmp/linuxdeploy "$base/linuxdeploy-x86_64.AppImage"
[ -x /tmp/appimagetool ] || curl -fsSL -o /tmp/appimagetool https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-x86_64.AppImage
chmod +x /tmp/linuxdeploy /tmp/appimagetool

if [ "$repack" != 1 ]; then
rm -rf AppDir && mkdir -p AppDir/usr/bin
cp -a build/linux/x64/release/bundle/. AppDir/usr/bin/
# vzor-web goes in after linuxdeploy, which would otherwise copy WebKit and its libraries inside.
mv AppDir/usr/bin/vzor-web /tmp/vzor-web 2>/dev/null || true
printf '[Desktop Entry]\nType=Application\nName=Vzor\nComment=Kinogo client\nExec=vzor %%U\nIcon=vzor\nCategories=AudioVideo;Video;Player;\nMimeType=x-scheme-handler/vzor;\nTerminal=false\n' > /tmp/vzor.desktop
cp ../brand/vzor-icon.svg /tmp/vzor.svg
ex=()
for l in 'libgtk-3.so*' 'libgdk-3.so*' 'libgdk_pixbuf-2.0.so*' 'libglib-2.0.so*' 'libgobject-2.0.so*' 'libgio-2.0.so*' \
         'libgmodule-2.0.so*' 'libpango*' 'libcairo*' 'libatk*' 'libatspi.so*' 'libharfbuzz.so*' 'libepoxy.so*' \
         'libwayland-*' 'libxkbcommon*' 'libdbus-1.so*' 'libsystemd.so*' 'libvulkan.so*' 'libdrm.so*' 'libgbm.so*' \
         'libpulse*.so*' 'libasound.so*'; do ex+=("--exclude-library=$l"); done
/tmp/linuxdeploy --appdir AppDir -e AppDir/usr/bin/vzor --deploy-deps-only AppDir/usr/bin/lib \
  -d /tmp/vzor.desktop -i /tmp/vzor.svg "${ex[@]}"
if [ -f /tmp/vzor-web ]; then cp /tmp/vzor-web AppDir/usr/bin/vzor-web; fi
# The icon file managers show for the AppImage (the AppImage catalog requires it; SVG not accepted).
rm -f AppDir/.DirIcon  # linuxdeploy may have made it a link to the SVG
cp ../brand/vzor-icon-256.png AppDir/.DirIcon
# Flutter finds lib/ and data/ next to the program, so AppRun starts it where it is.
rm -f AppDir/AppRun
printf '#!/bin/sh\nhere="$(dirname "$(readlink -f "$0")")"\nexport LD_LIBRARY_PATH="$here/usr/bin/lib:$here/usr/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"\nexec "$here/usr/bin/vzor" "$@"\n' > AppDir/AppRun
chmod +x AppDir/AppRun
fi
# The torrent engine (native/torrent/build-linux.sh), when built: next to Flutter's libraries.
if [ -f native/torrent/out/linux/libvzortorrent.so ]; then cp native/torrent/out/linux/libvzortorrent.so AppDir/usr/bin/lib/; fi
ARCH=x86_64 /tmp/appimagetool AppDir "$out/Vzor-linux-x86_64.AppImage"

# The archive: the same libraries next to the program (built on Ubuntu 22.04 it wants
# libmpv.so.1, which newer systems don't have).
rm -rf pkg && mkdir -p pkg/bundle
cp -a AppDir/usr/bin/. pkg/bundle/
cp -an AppDir/usr/lib/. pkg/bundle/lib/  # Flutter's own plugin files stay as they are
patchelf --set-rpath '$ORIGIN/lib' pkg/bundle/vzor
if [ -f pkg/bundle/vzor-web ]; then patchelf --remove-rpath pkg/bundle/vzor-web; fi
tar -C pkg -czf "$out/Vzor-linux-x64.tar.gz" bundle

# The Debian/Ubuntu package (Vzor-linux-amd64.deb, also in the APT repository the release job
# keeps, .github/apt-publish.sh): the same folder into /opt/vzor, "vzor" on the PATH, the menu
# entry and the icon. WebKitGTK (vzor-web, the site's pages) and GTK come from the system.
ver=$(grep -m1 '^version:' pubspec.yaml | sed 's/version: *//; s/+.*//')
d=$(mktemp -d)/vzor
mkdir -p "$d/DEBIAN" "$d/opt/vzor" "$d/usr/bin" "$d/usr/share/applications" \
  "$d/usr/share/icons/hicolor/scalable/apps" "$d/usr/share/icons/hicolor/256x256/apps"
cp -a pkg/bundle/. "$d/opt/vzor/"
ln -s /opt/vzor/vzor "$d/usr/bin/vzor"
printf '[Desktop Entry]\nType=Application\nName=Vzor\nComment=Films, series and anime, watch together\nComment[ru]=Фильмы, сериалы и аниме, совместный просмотр\nExec=/opt/vzor/vzor %%U\nIcon=vzor\nCategories=AudioVideo;Video;Player;\nMimeType=x-scheme-handler/vzor;\nTerminal=false\n' \
  > "$d/usr/share/applications/com.nanomolydev.vzor.desktop"
cp ../brand/vzor-icon.svg "$d/usr/share/icons/hicolor/scalable/apps/vzor.svg"
cp ../brand/vzor-icon-256.png "$d/usr/share/icons/hicolor/256x256/apps/vzor.png"
cat > "$d/DEBIAN/control" <<CTL
Package: vzor
Version: $ver
Architecture: amd64
Maintainer: nanomolydev <nanomolydev@users.noreply.github.com>
Installed-Size: $(du -sk "$d" | cut -f1)
Depends: libc6 (>= 2.35), libgtk-3-0 | libgtk-3-0t64, libwebkit2gtk-4.1-0, libasound2 | libasound2t64, libjack-jackd2-0 | libjack0, libusb-1.0-0
Recommends: libpulse0
Section: video
Priority: optional
Homepage: https://nanomolydev.github.io/Vzor/
Description: Films, series and anime without the site's ads, watch together
 Vzor opens a film catalogue site in its own interface and plays the video in its
 own player: downloads, picture in picture, rooms with a shared pause and voice chat.
CTL
dpkg-deb --root-owner-group -Zxz --build "$d" "$out/Vzor-linux-amd64.deb"
dpkg-deb --info "$out/Vzor-linux-amd64.deb" | sed -n '1,12p'
