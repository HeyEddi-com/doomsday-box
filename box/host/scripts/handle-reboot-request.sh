#!/usr/bin/env bash
# Handle a hub UI reboot request (written by the API into /var/lib/doombox/power/).
# Installed as /usr/local/sbin/doombox-handle-reboot-request
set -euo pipefail

FLAG="${DOOMBOX_REBOOT_FLAG:-/var/lib/doombox/power/reboot-requested}"

if [[ ! -f "${FLAG}" ]]; then
  exit 0
fi

rm -f "${FLAG}"
logger -t doombox "hub UI requested host reboot"
# Brief delay so the API can finish returning HTTP 200 to the browser.
sleep 2
exec systemctl reboot
