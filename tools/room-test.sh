#!/bin/bash
# Room self-check on this Mac: two copies of the installed app, a host and a guest, each on its
# own player, make a room and follow one another; the host jumps and switches episodes.
# Usage: tools/room-test.sh HOST_PROVIDER GUEST_PROVIDER [SCRIPT_JSON] [QUIT_SECS]
# Providers: alloha (ACDN), kinoton (KINOGO), collaps (CCDN). Logs: events-host/guest.jsonl.
APP=/Applications/Vzor.app/Contents/MacOS/Vzor
DIR="/Users/$(id -un)/Library/Containers/com.nanomolydev.vzor/Data/Library/Application Support/com.nanomolydev.vzor"
URL=${URL:-https://kinogo-films.vip/43309-pacany.html}
EP=${EP:-1-8}
AT=${AT:-120}
SCRIPT=${3:-'[[150,"seek",900],[330,"episode","1-7",300],[510,"seek",1500],[690,"quit"]]'}
QUIT=${4:-700}
# Emil's own copy (its log is events.jsonl; the test copies write events-host/guest) used in the
# last 3 minutes is left alone: on 9.12 a self-check closed his room with the phone.
L="$DIR/events.jsonl"
if pgrep -x Vzor >/dev/null && [ -z "$FORCE" ] && [ -f "$L" ] && [ $(( $(date +%s) - $(stat -f %m "$L") )) -lt 180 ]; then
  echo "Vzor is in use (events.jsonl written in the last 3 min): not touched. FORCE=1 to close it."
  exit 3
fi
pkill -x Vzor; sleep 2
# The Mac stays awake with its screen on while the copies play: asleep, they stood still.
caffeinate -dimsu -w $$ &
rm -f "$DIR/events-host.jsonl" "$DIR/events-guest.jsonl" "$DIR/autotest-code.txt"
# HOST_BOUNDS / GUEST_BOUNDS='[x,y,w,h]' place the windows (bigger ones to film a demo).
cfg() { printf '{"role":"%s","prov":"%s","url":"%s","title":"Пацаны","ep":"%s","at":%s,"script":%s,"quit":%s,"bounds":%s}' "$1" "$2" "$URL" "$EP" "$AT" "$SCRIPT" "$QUIT" "${3:-null}"; }
E="env -u https_proxy -u http_proxy -u HTTPS_PROXY -u HTTP_PROXY -u all_proxy -u ALL_PROXY -u no_proxy -u NO_PROXY -u NODE_USE_ENV_PROXY"
$E open -n -W -a /Applications/Vzor.app --env VZOR_AUTOTEST="$(cfg host "$1" "$HOST_BOUNDS")" &
H=$!
sleep 5
$E open -n -W -a /Applications/Vzor.app --env VZOR_AUTOTEST="$(cfg guest "$2" "$GUEST_BOUNDS")" &
G=$!
# A safety stop for this run only: the one of a run before is called off first (it closed the
# copies of the next run midway).
T=/tmp/vzor-room-test.timer
[ -f $T ] && kill "$(cat $T)" 2>/dev/null
( sleep $((QUIT + 300)); pkill -x Vzor ) &
echo $! > $T
wait $H $G
kill "$(cat $T)" 2>/dev/null; rm -f $T
echo "done $1 -> $2"
