#!/usr/bin/env bash
# GUI package manager launchers, .deb MIME default, hide broken Software stores.
set -euo pipefail

HELP="/usr/local/share/doombox-desktop-help"

mkdir -p /usr/local/share/applications /etc/xdg \
  /config/Desktop /config/.config /config/.local/share/applications

if [[ -d "${HELP}" ]]; then
  install -m 0755 "${HELP}/doombox-synaptic" /usr/local/bin/doombox-synaptic
  install -m 0755 "${HELP}/doombox-gdebi" /usr/local/bin/doombox-gdebi
  install -m 0644 "${HELP}/synaptic.desktop" /usr/local/share/applications/synaptic.desktop
  install -m 0644 "${HELP}/gdebi.desktop" /usr/local/share/applications/gdebi.desktop
  install -m 0644 "${HELP}/gdebi.desktop" /usr/local/share/applications/gdebi-gtk.desktop
  install -m 0644 "${HELP}/mimeapps.list" /etc/xdg/mimeapps.list
  install -m 0644 "${HELP}/synaptic.desktop" /config/Desktop/Package-Manager.desktop
  chmod a+x /config/Desktop/Package-Manager.desktop
  # Always refresh the wrapper (bind-mounted help dir can update without image rebuild).
  # User MIME defaults (do not overwrite if the user already set a handler)
  if [[ ! -f /config/.config/mimeapps.list ]]; then
    install -m 0644 "${HELP}/mimeapps.list" /config/.config/mimeapps.list
  fi
fi

# Hide PackageKit / GNOME Software if the base image still ships them.
for name in \
  gnome-software.desktop \
  org.gnome.Software.desktop \
  ubuntu-software.desktop \
  software-properties-gtk.desktop \
  io.snapcraft.Store.desktop
do
  cat >"/usr/local/share/applications/${name}" <<'EOF'
[Desktop Entry]
Type=Application
Name=Software
NoDisplay=true
Hidden=true
EOF
done

# Allow pkexec package tools without an auth agent (container has passwordless sudo).
if [[ -d /etc/polkit-1/rules.d ]]; then
  cat >/etc/polkit-1/rules.d/49-doombox-package-manager.rules <<'EOF'
polkit.addRule(function(action, subject) {
    if (subject.user == "abc") {
        if (action.id.indexOf("org.debian.apt") == 0 ||
            action.id.indexOf("org.freedesktop.packagekit") == 0 ||
            action.id.indexOf("com.ubuntu.pkexec.gdebi") == 0 ||
            action.id.indexOf("com.ubuntu.pkexec.synaptic") == 0) {
            return polkit.Result.YES;
        }
    }
});
EOF
fi

if id abc >/dev/null 2>&1; then
  chown abc:abc /config/Desktop/Package-Manager.desktop /config/.config/mimeapps.list 2>/dev/null || true
fi
