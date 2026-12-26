#!/usr/bin/env bash
# Run from a terminal in the graphical session. No installations or recordings.
set -eu
export LC_ALL=C
if [[ $(uname -s) != Linux ]]; then
  echo 'Run this check in a Linux desktop session on the target machine.' >&2
  exit 2
fi
if (( EUID == 0 )); then
  echo 'Run this check as the desktop user without sudo.' >&2
  exit 2
fi

printf 'Architecture   %s\n' "$(uname -m)"
printf 'Page size      %s bytes\n' "$(getconf PAGESIZE)"
awk '/^MemTotal:/ {printf "Usable RAM     %.1f GiB\n", $2 / 1048576}' /proc/meminfo
df -Pk "$HOME" | awk 'NR == 2 {printf "Home free      %.1f GiB\n", $4 / 1048576}'
if [[ $(uname -m) == x86_64 ]]; then
  if grep -qw avx2 /proc/cpuinfo; then
    echo 'AVX2           available'
  else
    echo 'AVX2           unavailable, use baseline worker'
  fi
fi
if command -v omarchy-version >/dev/null; then
  printf 'Omarchy        %s\n' "$(omarchy-version 2>/dev/null || echo unknown)"
else
  echo 'Omarchy        version tool missing'
fi
if command -v omarchy-hw-platform >/dev/null; then
  printf 'Platform       %s\n' "$(omarchy-hw-platform 2>/dev/null || echo unknown)"
fi
if [[ -n ${WAYLAND_DISPLAY:-} && -n ${HYPRLAND_INSTANCE_SIGNATURE:-} ]]; then
  echo 'Desktop        Hyprland environment detected'
else
  echo 'Desktop        check the local Hyprland session'
fi
if command -v wpctl >/dev/null && wpctl get-volume @DEFAULT_AUDIO_SOURCE@ >/dev/null 2>&1; then
  echo 'Audio          default input found, signal still untested'
else
  echo 'Audio          check PipeWire and the default source'
fi
for tool in git rustc cargo cmake ninja cc c++ pkg-config readelf wpctl pw-record \
            hyprctl wtype omarchy-dictation omarchy-default-dictation omarchy-dictation-use; do
  if command -v "$tool" >/dev/null; then
    printf '  %-28s found\n' "$tool"
  else
    printf '  %-28s missing\n' "$tool"
  fi
done
if command -v pkg-config >/dev/null; then
  for lib in libpipewire-0.3 gtk4 sqlite3; do
    if pkg-config --exists "$lib"; then
      printf '  %-28s found\n' "$lib"
    else
      printf '  %-28s missing\n' "$lib"
    fi
  done
fi
echo 'Inventory complete. Missing optional tools do not block the first audio check.'
