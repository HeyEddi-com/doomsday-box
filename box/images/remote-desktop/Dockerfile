# syntax=docker/dockerfile:1
# Debian XFCE webtop with a working GUI package manager + everyday desktop apps.
# Upstream ubuntu-xfce ships Ubuntu Software / PackageKit, which cannot
# install .debs in this container (GDBus + apt sandbox). Synaptic + GDebi
# use sudo/apt and work with our persisted apt cache.
#
# Note: /usr/bin/bwrap is replaced at runtime by our shim (glycin/GTK). Do not
# let apt upgrade bubblewrap in a running container — cont-init holds it.
# Prefer zathura over atril (atril → webkit → bubblewrap conflicts with the shim).
ARG WEBTOP_BASE=lscr.io/linuxserver/webtop:debian-xfce
FROM ${WEBTOP_BASE}

# Optional pin for Slack .deb (empty = discover latest amd64 from slack.com).
ARG SLACK_VERSION=
# Set to 0 to skip Cursor / VS Code / Slack (smaller image for CI experiments).
ARG INSTALL_PREBUILT_APPS=1

USER root
RUN apt-get update \
  && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
       synaptic \
       gdebi \
       # Sound UI (PulseAudio already runs; panel + mixer were missing)
       pavucontrol \
       xfce4-pulseaudio-plugin \
       # Archives
       engrampa \
       thunar-archive-plugin \
       zip \
       unzip \
       p7zip-full \
       # Viewers / capture (zathura avoids webkit/bubblewrap)
       ristretto \
       zathura \
       zathura-pdf-poppler \
       xfce4-screenshooter \
       # Desktop utils
       xfce4-notifyd \
       xfce4-clipman \
       xfce4-clipman-plugin \
       galculator \
       htop \
       # Lean media player
       mpv \
       # Needed to fetch vendor .debs at build time
       curl \
       ca-certificates \
  && apt-mark hold bubblewrap \
  && (DEBIAN_FRONTEND=noninteractive apt-get purge -y --auto-remove \
        gnome-software gnome-software-plugin-snap packagekit ubuntu-software \
        2>/dev/null || true) \
  && rm -rf /var/lib/apt/lists/*

COPY install-prebuilt-apps.sh /usr/local/sbin/doombox-install-prebuilt-apps.sh
RUN chmod 0755 /usr/local/sbin/doombox-install-prebuilt-apps.sh \
  && if [ "${INSTALL_PREBUILT_APPS}" = "1" ]; then \
       apt-get update \
       && SLACK_VERSION="${SLACK_VERSION}" \
            /usr/local/sbin/doombox-install-prebuilt-apps.sh \
       && rm -rf /var/lib/apt/lists/*; \
     else \
       echo "Skipping prebuilt apps (INSTALL_PREBUILT_APPS=${INSTALL_PREBUILT_APPS})"; \
     fi
