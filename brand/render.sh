#!/bin/sh
cd "$(dirname "$0")"
for f in "$@"; do
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --disable-gpu --hide-scrollbars --window-size=${W:-1024},${H:-1024} --default-background-color=00000000 --screenshot="$PWD/${f%.svg}.png" "file://$PWD/$f" >/dev/null 2>&1
done
