#!/bin/bash
# Renders mock.html into App Store screenshots with headless Chrome:
#   large/  1320x2868 (6.9" iPhone)    medium/  1206x2622 (6.3" iPhone)
set -euo pipefail
cd "$(dirname "$0")"
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
for size in large:440x956 medium:402x874; do
  dir=${size%%:*} dims=${size#*:}
  mkdir -p "$dir"
  n=1
  for s in locks locked idle shield emergency onboarding; do
    "$CHROME" --headless=new --disable-gpu --hide-scrollbars --allow-file-access-from-files \
      --force-device-scale-factor=3 --window-size="${dims/x/,}" --virtual-time-budget=1500 \
      --screenshot="$PWD/$dir/$n-$s.png" "file://$PWD/mock.html?w=${dims%%x*}#$s" 2>/dev/null
    n=$((n + 1))
  done
done
sips -g pixelWidth -g pixelHeight large/*.png medium/*.png | grep -v "^$"
