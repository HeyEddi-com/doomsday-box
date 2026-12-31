#!/usr/bin/env bash
# Everyday desktop affordances: volume panel icon, Volume Control launcher,
# and ensure Package Manager desktop icon stays executable.
set -euo pipefail

HELP="/usr/local/share/doombox-desktop-help"
CFG_XML="/config/.config/xfce4/xfconf/xfce-perchannel-xml"
PANEL_XML="${CFG_XML}/xfce4-panel.xml"
PANEL_PLUGIN_DIR="/usr/share/xfce4/panel/plugins"

# Runtime bwrap is our shim mount — never let apt replace /usr/bin/bwrap.
apt-mark hold bubblewrap >/dev/null 2>&1 || true

mkdir -p /usr/local/share/applications /config/Desktop "${CFG_XML}"

if [[ -d "${HELP}" ]]; then
  if [[ -f "${HELP}/pavucontrol.desktop" ]]; then
    install -m 0644 "${HELP}/pavucontrol.desktop" \
      /usr/local/share/applications/doombox-volume-control.desktop
    install -m 0644 "${HELP}/pavucontrol.desktop" \
      /config/Desktop/Volume-Control.desktop
    chmod a+x /config/Desktop/Volume-Control.desktop
  fi
  if [[ -f "${HELP}/synaptic.desktop" ]]; then
    install -m 0644 "${HELP}/synaptic.desktop" \
      /config/Desktop/Package-Manager.desktop
    chmod a+x /config/Desktop/Package-Manager.desktop
  fi
fi

# Seed / repair panel plugins. XFCE panel IDs are the .desktop basename
# (e.g. xfce4-clipman-plugin), not always X-XFCE-Module (clipman).
python3 - <<'PY'
from pathlib import Path
import xml.etree.ElementTree as ET

path = Path("/config/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml")
plugin_dir = Path("/usr/share/xfce4/panel/plugins")
if not path.is_file():
    raise SystemExit(0)

# Panel config value → .desktop that must exist for the plugin to load.
# Also rewrite known wrong IDs left by older cont-init.
WANT = (
    ("pulseaudio", "pulseaudio.desktop"),
    ("xfce4-clipman-plugin", "xfce4-clipman-plugin.desktop"),
)
REWRITE = {
    "clipman": "xfce4-clipman-plugin",  # module name ≠ panel id
}


def desktop_present(desktop_name: str) -> bool:
    return (plugin_dir / desktop_name).is_file()


tree = ET.parse(path)
root = tree.getroot()

plugins = None
for p in root.findall("property"):
    if p.get("name") == "plugins":
        plugins = p
        break
if plugins is None:
    plugins = ET.SubElement(root, "property", {"name": "plugins", "type": "empty"})

changed = False
used_ids: set[int] = set()
id_to_kind: dict[int, str] = {}

for p in list(plugins.findall("property")):
    name = p.get("name") or ""
    if not name.startswith("plugin-"):
        continue
    try:
        pid = int(name.split("-", 1)[1])
    except ValueError:
        continue
    used_ids.add(pid)
    kind = p.get("value") or ""
    if kind in REWRITE:
        new_kind = REWRITE[kind]
        p.set("value", new_kind)
        kind = new_kind
        changed = True
        print(f"rewrote plugin-{pid} → {kind}")
    id_to_kind[pid] = kind

# Drop panel entries whose .desktop is missing (avoids "Plugin loading failure").
desktop_by_id = {panel_id: desk for panel_id, desk in WANT}
for p in list(plugins.findall("property")):
    name = p.get("name") or ""
    if not name.startswith("plugin-") or p.get("type") != "string":
        continue
    kind = p.get("value") or ""
    desk = desktop_by_id.get(kind)
    if desk is None:
        # Not one we manage — leave alone unless it's a known orphan rewrite target
        continue
    if not desktop_present(desk):
        try:
            pid = int(name.split("-", 1)[1])
        except ValueError:
            continue
        plugins.remove(p)
        used_ids.discard(pid)
        id_to_kind.pop(pid, None)
        changed = True
        print(f"removed missing plugin-{pid} ({kind})")

existing_kinds = set(id_to_kind.values())

want_add = []
for panel_id, desk in WANT:
    if panel_id not in existing_kinds and desktop_present(desk):
        want_add.append(panel_id)

if not want_add and not changed:
    print("panel sound/clipboard plugins OK")
    raise SystemExit(0)


def next_id() -> int:
    i = 1
    while i in used_ids:
        i += 1
    used_ids.add(i)
    return i


new_ids = []
for kind in want_add:
    pid = next_id()
    ET.SubElement(
        plugins,
        "property",
        {"name": f"plugin-{pid}", "type": "string", "value": kind},
    )
    id_to_kind[pid] = kind
    new_ids.append(pid)
    changed = True

panel1 = None
for panels in root.findall("property"):
    if panels.get("name") != "panels":
        continue
    for child in panels.findall("property"):
        if child.get("name") == "panel-1":
            panel1 = child
            break

if panel1 is None:
    tree.write(path, encoding="UTF-8", xml_declaration=True)
    print("updated plugins", want_add, "ids", new_ids, "(no panel-1 ids)")
    raise SystemExit(0)

ids_prop = None
for child in panel1.findall("property"):
    if child.get("name") == "plugin-ids":
        ids_prop = child
        break
if ids_prop is None:
    ids_prop = ET.SubElement(panel1, "property", {"name": "plugin-ids", "type": "array"})

order: list[int] = []
for v in list(ids_prop):
    if v.tag == "value" and v.get("type") == "int":
        try:
            order.append(int(v.get("value")))
        except (TypeError, ValueError):
            pass
        ids_prop.remove(v)

# Drop ids whose plugin entry was removed
order = [pid for pid in order if pid in id_to_kind]

# Append newly added ids before clock/actions if not already listed
for pid in new_ids:
    if pid in order:
        continue
    anchor = None
    for i, existing in enumerate(order):
        if id_to_kind.get(existing) == "clock":
            anchor = i
            break
    if anchor is None:
        for i, existing in enumerate(order):
            if id_to_kind.get(existing) == "actions":
                anchor = i
                break
    if anchor is None:
        order.append(pid)
    else:
        order.insert(anchor, pid)

for pid in order:
    ET.SubElement(ids_prop, "value", {"type": "int", "value": str(pid)})

tree.write(path, encoding="UTF-8", xml_declaration=True)
print("panel plugins updated; added:", want_add, "ids", new_ids)
PY

if id abc >/dev/null 2>&1; then
  chown abc:abc /config/Desktop/Volume-Control.desktop \
    /config/Desktop/Package-Manager.desktop 2>/dev/null || true
  chown abc:abc "${PANEL_XML}" 2>/dev/null || true
fi
