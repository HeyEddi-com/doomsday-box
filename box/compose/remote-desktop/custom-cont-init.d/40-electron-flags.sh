#!/usr/bin/env bash
# Ensure Electron desktop launchers keep --no-sandbox after package updates.
# Preinstalled Cursor / VS Code / Slack need this inside the webtop container.
set -euo pipefail

patch_electron_desktop() {
  local desktop="$1"
  [[ -f "${desktop}" ]] || return 0
  if grep -qE -- '--no-sandbox' "${desktop}"; then
    return 0
  fi
  sed -i -E \
    's|^(Exec=[^%]*[^[:space:]])( %.*)?$|\1 --no-sandbox --disable-gpu-sandbox\2|' \
    "${desktop}" || true
}

for f in \
  /usr/share/applications/code.desktop \
  /usr/share/applications/code-url-handler.desktop \
  /usr/share/applications/cursor.desktop \
  /usr/share/applications/cursor-url-handler.desktop \
  /usr/share/applications/slack.desktop
do
  patch_electron_desktop "${f}"
done
