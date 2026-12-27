#!/bin/bash
# Runs in the Android TV emulator (tv-test.yml): installs Vzor, drives it with the remote's keys
# only (D-pad, OK, Back) and saves a screenshot after each step to $1, with the log.
out=${1:-tvshots}; mkdir -p "$out"
apk=$(ls out/*.apk | head -1)
adb wait-for-device
adb shell 'while [ "$(getprop sys.boot_completed)" != 1 ]; do sleep 2; done'
adb shell settings put global window_animation_scale 0
adb install -r -g "$apk" >/dev/null && echo "installed $apk"
adb logcat -c
start=$(date +%s)
adb shell monkey -p com.nanomolydev.vzor -c android.intent.category.LEANBACK_LAUNCHER 1 >/dev/null 2>&1
n=0
shot() { n=$((n+1)); f=$(printf '%s/%02d-%s.png' "$out" $n "$1"); adb exec-out screencap -p > "$f"; echo "shot $f (+$(( $(date +%s) - start ))s)"; }
key() { adb shell input keyevent "$1"; sleep "${2:-2}"; }
sleep 8; shot start
sleep 12; shot after20s
# The remote: every step is a key, and a screenshot shows where the focus went.
for step in DPAD_DOWN DPAD_DOWN DPAD_RIGHT DPAD_RIGHT DPAD_CENTER; do key KEYCODE_$step; shot "$step"; done
sleep 6; shot opened
for step in DPAD_DOWN DPAD_DOWN DPAD_CENTER; do key KEYCODE_$step; shot "$step"; done
sleep 6; shot after-ok
key KEYCODE_BACK; shot back
key KEYCODE_BACK; shot back2
key KEYCODE_DPAD_UP; shot up
key KEYCODE_DPAD_LEFT; shot left
key KEYCODE_DPAD_CENTER 4; shot left-ok
# The side rail: Left from the edge of a screen gets there, Down + OK opens Search, Right goes back.
key KEYCODE_BACK; shot back3
for i in 1 2 3 4 5 6; do key KEYCODE_DPAD_LEFT 1; done; shot rail
key KEYCODE_DPAD_DOWN; shot rail-down
key KEYCODE_DPAD_CENTER 3; shot rail-search
key KEYCODE_DPAD_RIGHT; shot rail-right
# "Моё" by remote: the rail's third item, then into the screen and around it.
for i in 1 2 3 4 5 6; do key KEYCODE_DPAD_LEFT 1; done
key KEYCODE_DPAD_DOWN 1; key KEYCODE_DPAD_CENTER 3; shot my
key KEYCODE_DPAD_RIGHT; shot my-right
for step in DOWN DOWN DOWN RIGHT RIGHT DOWN DOWN UP UP UP UP LEFT; do key KEYCODE_DPAD_$step; shot "my-$step"; done
# Back from a playing film: the player closes, the app stays.
key KEYCODE_HOME 3; adb shell monkey -p com.nanomolydev.vzor -c android.intent.category.LEANBACK_LAUNCHER 1 >/dev/null 2>&1; sleep 6; shot back-to-app
# Back out of the app: from wherever it is, Back leads home, asks once and then leaves.
front() { adb shell dumpsys activity activities | grep -m1 -E 'topResumedActivity|mResumedActivity' | grep -c com.nanomolydev.vzor; }
left=no
for i in 1 2 3 4 5 6 7 8; do key KEYCODE_BACK 1; shot "leave-$i"; [ "$(front)" = 0 ] && { left="after $i"; break; }; done
echo "LEFT BY BACK: $left"
adb shell monkey -p com.nanomolydev.vzor -c android.intent.category.LEANBACK_LAUNCHER 1 >/dev/null 2>&1; sleep 4; shot returned
echo "BACK IN FRONT: $(front)"
adb logcat -d > "$out/logcat.txt"
grep -E 'flutter|vzor|FATAL|AndroidRuntime' "$out/logcat.txt" | tail -80 > "$out/logcat-vzor.txt"
# The app's own events (VZOR_ECHO build): what loaded and how long it took.
grep -o 'VZOR {.*' "$out/logcat.txt" > "$out/events.txt"; echo "events: $(wc -l < "$out/events.txt")"
grep -E '"c":"(site|http|dns|app)"' "$out/events.txt" | head -60
adb shell dumpsys meminfo com.nanomolydev.vzor | grep -E 'TOTAL|Native Heap' | head -3
echo done
