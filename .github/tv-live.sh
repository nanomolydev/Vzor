#!/bin/bash
# Inside the emulator runner (tv-live.yml): installs Vzor, opens it, and exposes this runner's adb
# server (5037, already trusted by the emulator, so no key to allow) and scrcpy's video port (27183)
# over two Cloudflare quick tunnels for $MINUTES minutes. Their names go into the commit's "tv-live"
# status (readable while the job runs, unlike its log). On the Mac:
#   cloudflared access tcp --hostname ADB_NAME --url 127.0.0.1:15037
#   cloudflared access tcp --hostname VIDEO_NAME --url 127.0.0.1:27183
#   ADB_SERVER_SOCKET=tcp:127.0.0.1:15037 scrcpy -s emulator-5554 --force-adb-forward
# The snapshot's clock stays at the day it was made: servers' certificates were "not yet valid" and
# signing in failed (25.12).
adb shell settings put global auto_time 0
adb shell cmd alarm set-time "$(date +%s)000"
adb shell date
adb install -r out/Vzor-tv-x86_64.apk
adb shell monkey -p com.nanomolydev.vzor -c android.intent.category.LEANBACK_LAUNCHER 1 >/dev/null 2>&1
adb version | head -2
status() {
  curl -s -X POST -H "Authorization: Bearer $GH_TOKEN" -H 'Accept: application/vnd.github+json' \
    "https://api.github.com/repos/$GITHUB_REPOSITORY/statuses/$GITHUB_SHA" \
    -d "{\"state\":\"$1\",\"context\":\"${3:-tv-live}\",\"description\":\"$2\"}" >/dev/null
}
# One quick tunnel for a local port; prints its name once Cloudflare gives it (the log's first
# line already names trycloudflare.com, the tunnel's own https:// address comes a few seconds later).
tunnel() {
  local log="$RUNNER_TEMP/cf-$1.log"
  nohup "$RUNNER_TEMP/cloudflared" tunnel --no-autoupdate --url "tcp://127.0.0.1:$1" > "$log" 2>&1 &
  for i in $(seq 1 90); do grep -qE 'https://[a-z0-9-]+\.trycloudflare\.com' "$log" && break; sleep 1; done
  grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' "$log" | head -1 | sed 's#https://##'
}
up() {
  pkill -f 'cloudflared tunnel' 2>/dev/null
  a=$(tunnel 5037); v=$(tunnel 27183)
  echo "TUNNELS adb=$a video=$v"
  status pending "$a $v"
}
up
echo "### Vzor TV emulator: adb $a, video $v" >> "$GITHUB_STEP_SUMMARY"
# A new commit in the followed branch that changes the app: built here (Gradle and Dart redo only
# what changed) and put over the installed one, the emulator and the tunnels stay as they are.
have=$(git rev-parse HEAD)
follow() {
  git fetch -q --depth 1 origin "refs/heads/$FOLLOW" 2>/dev/null || return
  local new; new=$(git rev-parse FETCH_HEAD)
  [ "$new" = "$have" ] && return
  if git diff --quiet "$have" "$new" -- app; then have=$new; return; fi
  have=$new
  status pending "building ${new:0:7}" tv-live-app
  git checkout -q "$new" -- app
  if (cd app && flutter build apk --release --target-platform android-x64 \
      --dart-define=VZOR_BUILD="$(git log -1 --format='%h %ad' --date=format:%d.%m "$new")") &&
    adb install -r app/build/app/outputs/flutter-apk/app-release.apk; then
    adb shell monkey -p com.nanomolydev.vzor -c android.intent.category.LEANBACK_LAUNCHER 1 >/dev/null 2>&1
    status success "installed ${new:0:7}" tv-live-app
  else
    status failure "failed ${new:0:7}" tv-live-app
  fi
}
end=$(( $(date +%s) + ${MINUTES:-60} * 60 ))
while [ "$(date +%s)" -lt "$end" ]; do
  sleep 10
  [ -z "$FOLLOW" ] || follow
  [ "$(pgrep -fc 'cloudflared tunnel')" -ge 2 ] || up
done
status success ended
echo done
