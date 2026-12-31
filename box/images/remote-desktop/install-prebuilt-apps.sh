#!/usr/bin/env bash
# Bake Cursor, VS Code, and Slack into the Debian webtop image.
# Invoked at image build time (root). Uses TARGETARCH / dpkg architecture.
set -euo pipefail

ARCH="$(dpkg --print-architecture)"
TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT

install_deb() {
  local name="$1" url="$2" out="${TMP}/${1}.deb"
  echo "==> ${name}: ${url}"
  curl -fsSL --retry 3 --retry-delay 2 -o "${out}" "${url}"
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${out}"
}

# Electron apps in containers often need --no-sandbox (seccomp may still help).
patch_electron_desktop() {
  local desktop="$1"
  [[ -f "${desktop}" ]] || return 0
  if grep -qE -- '--no-sandbox' "${desktop}"; then
    return 0
  fi
  # Append flags to Exec= lines that launch the app binary (skip %U-only helpers).
  sed -i -E \
    's|^(Exec=[^%]*[^[:space:]])( %.*)?$|\1 --no-sandbox --disable-gpu-sandbox\2|' \
    "${desktop}" || true
}

echo "==> Preinstall desktop apps for arch=${ARCH}"

# --- VS Code (stable .deb) ---
case "${ARCH}" in
  amd64) install_deb code "https://code.visualstudio.com/sha/download?build=stable&os=linux-deb-x64" ;;
  arm64) install_deb code "https://code.visualstudio.com/sha/download?build=stable&os=linux-deb-arm64" ;;
  *) echo "WARN: skipping VS Code on unsupported arch ${ARCH}" ;;
esac

# --- Cursor (golden channel .deb; APT repo is unreliable) ---
case "${ARCH}" in
  amd64) install_deb cursor "https://api2.cursor.sh/updates/download/golden/linux-x64-deb/cursor/latest" ;;
  arm64) install_deb cursor "https://api2.cursor.sh/updates/download/golden/linux-arm64-deb/cursor/latest" ;;
  *) echo "WARN: skipping Cursor on unsupported arch ${ARCH}" ;;
esac

# --- Slack (official .deb; amd64 only as of 2026) ---
if [[ "${ARCH}" == "amd64" ]]; then
  SLACK_VERSION="${SLACK_VERSION:-}"
  if [[ -z "${SLACK_VERSION}" ]]; then
    html="${TMP}/slack.html"
    curl -fsSL -A 'Mozilla/5.0' -o "${html}" 'https://slack.com/downloads/linux' || true
    # Prefer versions that actually host a .deb (newest first).
    mapfile -t cands < <(
      grep -oE '\b4\.[0-9]+\.[0-9]+\b' "${html}" 2>/dev/null \
        | sort -t. -k1,1n -k2,2n -k3,3n -u \
        | tac
    ) || true
    if ((${#cands[@]} > 0)); then
      for v in "${cands[@]}"; do
        url="https://downloads.slack-edge.com/desktop-releases/linux/x64/${v}/slack-desktop-${v}-amd64.deb"
        code="$(curl -sSIL -o /dev/null -w '%{http_code}' "${url}" || true)"
        if [[ "${code}" == "200" ]]; then
          SLACK_VERSION="${v}"
          break
        fi
      done
    fi
  fi
  if [[ -z "${SLACK_VERSION}" ]]; then
    SLACK_VERSION="4.51.180"
    echo "WARN: Slack version discovery failed; falling back to ${SLACK_VERSION}"
  fi
  install_deb slack \
    "https://downloads.slack-edge.com/desktop-releases/linux/x64/${SLACK_VERSION}/slack-desktop-${SLACK_VERSION}-amd64.deb"
else
  echo "WARN: Slack desktop has no official ${ARCH} .deb; skipping"
fi

# Desktop launchers (names vary slightly by package version)
for f in \
  /usr/share/applications/code.desktop \
  /usr/share/applications/code-url-handler.desktop \
  /usr/share/applications/cursor.desktop \
  /usr/share/applications/cursor-url-handler.desktop \
  /usr/share/applications/slack.desktop
do
  patch_electron_desktop "${f}"
done

# Mark packages so apt restore after recreate does not treat them as "extra"
# beyond the image baseline (they are already in the image layers).
echo "==> Preinstalled apps ready (code / cursor / slack where available)"
