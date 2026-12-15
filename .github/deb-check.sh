#!/bin/bash
# Run inside a clean Debian or Ubuntu container (linux-test.yml):
#   bash .github/deb-check.sh <Vzor-linux-amd64.deb>
# Puts the package into a throwaway signed APT repository (apt-repo.sh) served over HTTP, adds it
# the way docs/install.sh does, installs vzor with apt and checks what got installed.
set -euo pipefail
deb=$(realpath "$1"); here=$(cd "$(dirname "$0")" && pwd)
export DEBIAN_FRONTEND=noninteractive SUDO=
apt-get update -q >/dev/null
apt-get install -yq gnupg apt-utils dpkg-dev python3 ca-certificates >/dev/null
export GNUPGHOME=$(mktemp -d)
gpg --batch --quiet --passphrase '' --quick-gen-key 'Vzor test <test@example.invalid>' rsa3072 sign never
gpg --export > /usr/share/keyrings/vzor.gpg
bash "$here/apt-repo.sh" "$deb" /srv/apt
(cd /srv/apt && python3 -m http.server 8765 >/dev/null 2>&1 &)
sleep 2
echo 'deb [arch=amd64 signed-by=/usr/share/keyrings/vzor.gpg] http://127.0.0.1:8765 ./' > /etc/apt/sources.list.d/vzor.list
apt-get update -q 2>&1 | tail -3
apt-get install -yq vzor 2>&1 | tail -3
need() { if eval "$1"; then echo "ok: $2"; else echo "FAILED: $2"; exit 1; fi; }
need 'dpkg -s vzor | grep -q "Status: install ok installed"' "vzor $(dpkg-query -W -f='${Version}' vzor) installed by apt"
need '[ "$(readlink -f /usr/bin/vzor)" = /opt/vzor/vzor ]' '/usr/bin/vzor'
need '[ -f /usr/share/applications/com.nanomolydev.vzor.desktop ] && [ -f /usr/share/icons/hicolor/scalable/apps/vzor.svg ]' 'menu entry and icon'
need '[ -f /opt/vzor/lib/libapp.so ] && [ -f /opt/vzor/lib/libvzortorrent.so ]' 'app code and the torrent engine'
missing=$(for f in /opt/vzor/vzor /opt/vzor/vzor-web /opt/vzor/lib/*.so*; do [ -f "$f" ] && ldd "$f" 2>/dev/null | grep 'not found' | sed "s#^#$(basename "$f"): #"; done | sort -u || true)
need '[ -z "$missing" ]' "all libraries found${missing:+: $missing}"
apt-get remove -yq vzor >/dev/null
need '[ ! -e /opt/vzor/vzor ]' 'removed'
