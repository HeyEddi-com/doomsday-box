#!/usr/bin/env bash
# Install the HeyEddi hub wallpaper and make it the XFCE desktop backdrop.
set -euo pipefail

HELP="/usr/local/share/doombox-desktop-help"
SRC="${HELP}/wallpaper/heyeddi-hub.png"
DEST_DIR="/usr/share/backgrounds/heyeddi"
DEST="${DEST_DIR}/heyeddi-hub.png"
USER_BG="/config/.local/share/backgrounds/heyeddi-hub.png"
USER_XML="/config/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-desktop.xml"
XDG_XML="/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-desktop.xml"

[[ -f "${SRC}" ]] || exit 0

install -d -m 0755 "${DEST_DIR}" /usr/share/xfce4/backdrops \
  /config/.local/share/backgrounds \
  /config/.config/xfce4/xfconf/xfce-perchannel-xml \
  /etc/xdg/xfce4/xfconf/xfce-perchannel-xml

install -m 0644 "${SRC}" "${DEST}"
install -m 0644 "${SRC}" /usr/share/xfce4/backdrops/heyeddi-hub.png
install -m 0644 "${SRC}" "${USER_BG}"

if [[ -f "${HELP}/doombox-set-wallpaper.sh" ]]; then
  install -m 0755 "${HELP}/doombox-set-wallpaper.sh" /usr/local/bin/doombox-set-wallpaper
fi
install -d -m 0755 /config/.config/autostart /etc/xdg/autostart
if [[ -f "${HELP}/heyeddi-wallpaper.desktop" ]]; then
  install -m 0644 "${HELP}/heyeddi-wallpaper.desktop" /etc/xdg/autostart/heyeddi-wallpaper.desktop
  install -m 0644 "${HELP}/heyeddi-wallpaper.desktop" /config/.config/autostart/heyeddi-wallpaper.desktop
fi

SEED=$(cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<channel name="xfce4-desktop" version="1.0">
  <property name="backdrop" type="empty">
    <property name="screen0" type="empty">
      <property name="monitor0" type="empty">
        <property name="workspace0" type="empty">
          <property name="color-style" type="int" value="0"/>
          <property name="image-style" type="int" value="5"/>
          <property name="last-image" type="string" value="${DEST}"/>
        </property>
      </property>
    </property>
  </property>
</channel>
EOF
)

[[ -f "${XDG_XML}" ]] || printf '%s\n' "${SEED}" >"${XDG_XML}"
[[ -f "${USER_XML}" ]] || printf '%s\n' "${SEED}" >"${USER_XML}"

DEST="${DEST}" python3 - <<'PY'
import os
import xml.etree.ElementTree as ET
from pathlib import Path

dest = os.environ["DEST"]


def child(parent: ET.Element, name: str) -> ET.Element | None:
    for c in parent.findall("property"):
        if c.get("name") == name:
            return c
    return None


def ensure(parent: ET.Element, name: str, typ: str, value: str | None = None) -> ET.Element:
    node = child(parent, name)
    if node is None:
        attrs = {"name": name, "type": typ}
        if value is not None:
            attrs["value"] = value
        return ET.SubElement(parent, "property", attrs)
    if value is not None:
        node.set("type", typ)
        node.set("value", value)
    return node


def patch(path: Path) -> None:
    if not path.is_file():
        return
    tree = ET.parse(path)
    root = tree.getroot()
    parent_map = {c: p for p in root.iter() for c in p}

    for last in list(root.iter("property")):
        if last.get("name") != "last-image":
            continue
        last.set("type", "string")
        last.set("value", dest)
        parent = parent_map.get(last)
        if parent is not None:
            ensure(parent, "image-style", "int", "5")
            ensure(parent, "color-style", "int", "0")

    backdrop = ensure(root, "backdrop", "empty")
    screen0 = ensure(backdrop, "screen0", "empty")
    monitor0 = ensure(screen0, "monitor0", "empty")
    workspace0 = ensure(monitor0, "workspace0", "empty")
    ensure(workspace0, "last-image", "string", dest)
    ensure(workspace0, "image-style", "int", "5")
    ensure(workspace0, "color-style", "int", "0")

    tree.write(path, encoding="UTF-8", xml_declaration=True)
    print(f"wallpaper applied: {path}")


for xml_path in (
    Path("/config/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-desktop.xml"),
    Path("/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-desktop.xml"),
):
    patch(xml_path)
PY

if id abc >/dev/null 2>&1; then
  chown abc:abc "${USER_XML}" "${USER_BG}" \
    /config/.config/autostart/heyeddi-wallpaper.desktop 2>/dev/null || true
fi
