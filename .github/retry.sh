#!/usr/bin/env bash
# Runs a build command again once when it fails: GitHub's machines sometimes get a broken download
# (Android NDK zip, media_kit's mpv archive) that is fine on the next try.
"$@" && exit 0
echo "::warning::Failed, trying once more in 20 s: $*"
sleep 20
exec "$@"
