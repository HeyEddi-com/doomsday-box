#!/usr/bin/env bash
# Show "HeyEddi" on the XFCE panel. Do not rename the Unix login (linuxserver
# webtop is hardcoded to user abc + PUID/PGID).
set -euo pipefail

DISPLAY_NAME="${DOOMBOX_DESKTOP_DISPLAY_NAME:-HeyEddi}"

if id abc >/dev/null 2>&1; then
  usermod -c "${DISPLAY_NAME}" abc >/dev/null 2>&1 || true
fi

PANEL_XML="/config/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml"
if [[ ! -f "${PANEL_XML}" ]]; then
  exit 0
fi

DISPLAY_NAME="${DISPLAY_NAME}" python3 - <<'PY'
import os
import xml.etree.ElementTree as ET
from pathlib import Path

path = Path("/config/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml")
title = os.environ.get("DISPLAY_NAME", "HeyEddi")
tree = ET.parse(path)
root = tree.getroot()

plugins = None
for p in root.findall("property"):
    if p.get("name") == "plugins":
        plugins = p
        break
if plugins is None:
    raise SystemExit(0)

# XFCE 4.20 actions plugin: FULLNAME=0 USERNAME=1 USERID=2 CUSTOM=3
changed = False
for plugin in plugins.findall("property"):
    name = plugin.get("name") or ""
    if not name.startswith("plugin-") or plugin.get("value") != "actions":
        continue

    def set_child(prop_name: str, typ: str, value: str) -> None:
        global changed
        child = None
        for c in plugin.findall("property"):
            if c.get("name") == prop_name:
                child = c
                break
        if child is None:
            child = ET.SubElement(plugin, "property", {"name": prop_name, "type": typ, "value": value})
            changed = True
            return
        if child.get("type") != typ or child.get("value") != value:
            child.set("type", typ)
            child.set("value", value)
            changed = True

    set_child("button-title", "uint", "3")
    set_child("custom-title", "string", title)

if changed:
    tree.write(path, encoding="UTF-8", xml_declaration=True)
    print(f"panel actions title -> {title}")
else:
    print("panel actions title already set")
PY

if id abc >/dev/null 2>&1; then
  chown abc:abc "${PANEL_XML}" 2>/dev/null || true
fi
