#!/bin/bash
# Room self-check on this Mac: two copies of the installed app, a host and a guest, each on its
# own player, make a room and follow one another; the host jumps and switches episodes.
# Usage: tools/room-test.sh HOST_PROVIDER GUEST_PROVIDER [SCRIPT_JSON] [QUIT_SECS]
# Providers: alloha (ACDN), kinoton (KINOGO), collaps (CCDN). Logs: events-host/guest.jsonl.
APP=/Applications/Vzor.app/Contents/MacOS/Vzor
DIR="/Users/$(id -un)/Library/Containers/com.kinogo.kinogo/Data/Library/Application Support/com.kinogo.kinogo"
URL=${URL:-https://kinogo-films.vip/43309-pacany.html}
EP=${EP:-1-8}
AT=${AT:-120}
SCRIPT=${3:-'[[150,"seek",900],[330,"episode","1-7",300],[510,"seek",1500],[690,"quit"]]'}
QUIT=${4:-700}
# The Mac stays awake with its screen on while the copies play: asleep, they stood still.
caffeinate -dimsu -w $$ &
rm -f "$DIR/events-host.jsonl" "$DIR/events-guest.jsonl" "$DIR/autotest-code.txt"
cfg() { printf '{"role":"%s","prov":"%s","url":"%s","title":"Пацаны","ep":"%s","at":%s,"script":%s,"quit":%s}' "$1" "$2" "$URL" "$EP" "$AT" "$SCRIPT" "$QUIT"; }
E="env -u https_proxy -u http_proxy -u HTTPS_PROXY -u HTTP_PROXY -u all_proxy -u ALL_PROXY -u no_proxy -u NO_PROXY -u NODE_USE_ENV_PROXY"
$E open -n -W -a /Applications/Vzor.app --env VZOR_AUTOTEST="$(cfg host "$1")" &
H=$!
sleep 5
$E open -n -W -a /Applications/Vzor.app --env VZOR_AUTOTEST="$(cfg guest "$2")" &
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
