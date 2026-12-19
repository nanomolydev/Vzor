#!/bin/bash
# Inside the emulator runner (tv-live.yml): installs Vzor, opens it, and exposes the emulator's adb
# (port 5555) over a Cloudflare quick tunnel for $MINUTES minutes. The tunnel's name goes into the
# commit's "tv-live" status (readable while the job runs, unlike its log) and the run summary.
# On the Mac: cloudflared access tcp --hostname NAME --url 127.0.0.1:15555, then
# adb connect 127.0.0.1:15555 && scrcpy -s 127.0.0.1:15555
adb install -r out/Vzor-tv-x86_64.apk
adb shell monkey -p com.nanomolydev.vzor -c android.intent.category.LEANBACK_LAUNCHER 1 >/dev/null 2>&1
# The Mac's public key: adbd asks each new computer to be allowed, and nobody can press OK here.
if [ -n "$ADBKEY" ]; then
  adb root >/dev/null 2>&1; sleep 4; adb wait-for-device
  printf '%s\n' "$ADBKEY" > "$RUNNER_TEMP/mac.pub"
  adb push "$RUNNER_TEMP/mac.pub" /data/local/tmp/mac.pub >/dev/null
  adb shell 'cat /data/local/tmp/mac.pub >> /data/misc/adb/adb_keys; chmod 640 /data/misc/adb/adb_keys; ls -la /data/misc/adb/'
fi
adb tcpip 5555 >/dev/null 2>&1 || true
sleep 3
adb forward tcp:5556 tcp:5555
status() {
  curl -s -X POST -H "Authorization: Bearer $GH_TOKEN" -H 'Accept: application/vnd.github+json' \
    "https://api.github.com/repos/$GITHUB_REPOSITORY/statuses/$GITHUB_SHA" \
    -d "{\"state\":\"$1\",\"context\":\"tv-live\",\"description\":\"$2\"}" >/dev/null
}
tunnel() {
  nohup "$RUNNER_TEMP/cloudflared" tunnel --no-autoupdate --url tcp://127.0.0.1:5556 > "$RUNNER_TEMP/cf.log" 2>&1 &
  # Its first line already names trycloudflare.com; the tunnel's own https:// address comes a few
  # seconds later.
  for i in $(seq 1 90); do grep -qE 'https://[a-z0-9-]+\.trycloudflare\.com' "$RUNNER_TEMP/cf.log" && break; sleep 1; done
  host=$(grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' "$RUNNER_TEMP/cf.log" | head -1 | sed 's#https://##')
  echo "TUNNEL $host"
  status pending "$host"
}
tunnel
echo "### Vzor TV emulator: $host" >> "$GITHUB_STEP_SUMMARY"
end=$(( $(date +%s) + ${MINUTES:-60} * 60 ))
while [ "$(date +%s)" -lt "$end" ]; do
  sleep 30
  pgrep -f 'cloudflared tunnel' >/dev/null || tunnel
done
status success ended
echo done
