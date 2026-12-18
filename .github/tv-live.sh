#!/bin/bash
# Inside the emulator runner (tv-live.yml): installs Vzor, opens it, and exposes the emulator's adb
# (port 5555) over bore.pub for $MINUTES minutes.
adb install -r out/Vzor-tv-x86_64.apk
adb shell monkey -p com.nanomolydev.vzor -c android.intent.category.LEANBACK_LAUNCHER 1 >/dev/null 2>&1
adb tcpip 5555 >/dev/null 2>&1 || true
sleep 3
adb forward tcp:5556 tcp:5555
nohup "$RUNNER_TEMP/bore" local 5556 --to bore.pub --port ${BORE_PORT:-54279} > "$RUNNER_TEMP/bore.log" 2>&1 &
for i in $(seq 1 30); do grep -q 'listening at' "$RUNNER_TEMP/bore.log" && break; sleep 1; done
addr=$(grep -o 'bore.pub:[0-9]*' "$RUNNER_TEMP/bore.log" | head -1)
echo "ADDRESS $addr"
{
  echo "### Vzor TV emulator: $addr"
  echo '```'
  echo "adb connect $addr && scrcpy -s $addr"
  echo '```'
} >> "$GITHUB_STEP_SUMMARY"
end=$(( $(date +%s) + ${MINUTES:-60} * 60 ))
while [ "$(date +%s)" -lt "$end" ]; do
  sleep 60
  pgrep -f 'bore local' >/dev/null || { nohup "$RUNNER_TEMP/bore" local 5556 --to bore.pub --port ${BORE_PORT:-54279} >> "$RUNNER_TEMP/bore.log" 2>&1 & sleep 5; grep -o 'bore.pub:[0-9]*' "$RUNNER_TEMP/bore.log" | tail -1 | sed 's/^/ADDRESS /'; }
done
echo done
