#!/bin/bash
# GitHub can take a moment to make a new asset available through both links.
# Keep the old Sparkle feed on main until the installer is reachable.
set -euo pipefail
version=${1:?Specify the release version}
image=${2:?Specify the reviewed DMG}
size=$(stat -f %z "$image")
[[ $size -gt 0 ]] || exit 1
base=https://github.com/vmlrodrigues/Siloquy/releases
for url in "$base/download/v$version/Siloquy.dmg" "$base/latest/download/Siloquy.dmg"; do
  for attempt in 1 2 3 4; do
    if response=$(curl --fail --silent --show-error --location --head --max-time 30 \
        --output /dev/null --write-out '%{http_code} %header{content-length}' "$url") &&
        [[ "$response" == "200 $size" ]]; then
      break
    fi
    if [[ $attempt == 4 ]]; then
      echo "Cannot verify $url ($size bytes). The GitHub release exists. Keep the previous Sparkle feed live." >&2
      exit 1
    fi
    sleep 5
  done
done
