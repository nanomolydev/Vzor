#!/bin/bash
# Makes a flat APT repository in a folder from one package, signed with the key in $GNUPGHOME:
#   .github/apt-repo.sh <package.deb> <folder>
# Used by apt-publish.sh (the real one) and deb-check.sh (a throwaway one in the test).
set -euo pipefail
deb=$(realpath "$1"); dir=$2
command -v apt-ftparchive >/dev/null && command -v dpkg-scanpackages >/dev/null ||
  { ${SUDO-sudo} apt-get install -yq apt-utils dpkg-dev >/dev/null; }
mkdir -p "$dir"; cd "$dir"
name="vzor_$(dpkg-deb -f "$deb" Version)_amd64.deb"
cp "$deb" "$name"
dpkg-scanpackages --multiversion . /dev/null > Packages 2>/dev/null
gzip -9 -kf Packages
apt-ftparchive -o APT::FTPArchive::Release::Origin=Vzor -o APT::FTPArchive::Release::Label=Vzor \
  -o APT::FTPArchive::Release::Architectures=amd64 release . > Release
gpg --batch --yes --clearsign -o InRelease Release
gpg --batch --yes -abs -o Release.gpg Release
echo "$name"
