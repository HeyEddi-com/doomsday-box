#!/usr/bin/env bash
# Apply HeyEddi wallpaper to every XFCE backdrop slot (Xvfb monitor names vary).
set -euo pipefail

IMG="${DOOMBOX_WALLPAPER:-/usr/share/backgrounds/heyeddi/heyeddi-hub.png}"
[[ -f "${IMG}" ]] || exit 0
command -v xfconf-query >/dev/null 2>&1 || exit 0

# Session bus may not be ready at first autostart tick.
for _ in 1 2 3 4 5 6 7 8; do
  if xfconf-query -c xfce4-desktop -l >/dev/null 2>&1; then
    break
  fi
  sleep 1
done

mapfile -t props < <(xfconf-query -c xfce4-desktop -l 2>/dev/null | grep -E '/last-image$' || true)
if ((${#props[@]} == 0)); then
  # Monitor name not registered yet — seed the common Xvfb/webtop slots.
  for p in \
    /backdrop/screen0/monitor0/workspace0/last-image \
    /backdrop/screen0/monitorVNC-0/workspace0/last-image \
    /backdrop/screen0/monitorXvfb/workspace0/last-image
  do
    xfconf-query -c xfce4-desktop -p "$p" -n -t string -s "${IMG}" 2>/dev/null || true
  done
  mapfile -t props < <(xfconf-query -c xfce4-desktop -l 2>/dev/null | grep -E '/last-image$' || true)
fi

for p in "${props[@]}"; do
  xfconf-query -c xfce4-desktop -p "$p" -s "${IMG}" 2>/dev/null || true
  style="${p%/last-image}/image-style"
  xfconf-query -c xfce4-desktop -p "$style" -n -t int -s 5 2>/dev/null || true
done
