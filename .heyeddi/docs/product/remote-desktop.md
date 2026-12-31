# Remote desktop (browser workspace)

**Last updated:** 2026-08-16  
**Status:** software shipped (compose + Settings). USB golden image is the next appliance track (`GOLDEN.md`).

## What this is

An authenticated **full Linux desktop in the browser** (`heyeddi/doombox-webtop`, Debian XFCE on linuxserver webtop / KasmVNC). **Cursor**, **VS Code**, and **Slack** (amd64) are preinstalled in the webtop image. The panel shows **HeyEddi**; the Unix login stays **`abc`** (linuxserver webtop requirement). This is not code-server and not a Cursor VS Code extension.

Default: **off**. Gateway path: `/desktop/`.

## Is it protected?

**Yes.** Flow: **hub address → sign in → open remote desktop**. Unsigned `/desktop/` does not work.

| Layer | Behavior |
|-------|----------|
| Gateway | `auth_request` checks dashboard session before proxying `/desktop/` |
| No cookie / signed out | **302** to `/login?next=/desktop/` — after sign-in, desktop opens |
| Host ports | Desktop is **not** published on the host; only via gateway |
| Toggle API | `POST /api/apps/remote-desktop` requires signed-in admin |

Anyone on the LAN who is **not** signed into the hub cannot open the desktop. (LAN HTTPS/TLS still later; treat LAN as trusted perimeter for v0.)

## Enable from the UI

1. Sign in to `http://box.local/` (or `http://127.0.0.1:${GATEWAY_HTTP_PORT}` in compose dev; this workstation: `:8089`).
2. **Settings → Remote desktop** → flip **Enable remote desktop**.
3. Wait until status shows **Ready** (first pull can take several minutes).
4. Click **Open remote desktop** (opens `/desktop/` in a **new tab**).

If the desktop is stuck or acting oddly: **Restart desktop** (same Settings panel). Status shows **Restarting…**, then **Desktop is up again** when Ready. Open desktop tabs disconnect until then.

Home also shows **Open remote desktop** when the box is claimed (active once Ready).

**Box reboot:** Settings → Power → **Reboot box**. Hub goes dark; the Settings tab polls `/api/health` and shows **Box is up again** when the appliance returns. Host path: API writes `/var/lib/doombox/power/reboot-requested`; `doombox-reboot.path` runs `systemctl reboot` (install via `doombox-install-compose-boot`).

## Console fallback

```bash
sudo doombox-enable-remote-desktop
sudo doombox-disable-remote-desktop
```

## Install software

This desktop is **Debian**. Ubuntu Software / PackageKit are hidden — they fail in the container.

| Want | Do this |
|------|---------|
| Cursor / VS Code / Slack | Applications menu (baked into `heyeddi/doombox-webtop`) |
| Packages from Debian (git, codecs, …) | Applications → **Package Manager** (Synaptic), or the desktop icon |
| Extra downloaded `.deb` | Save in `~/Downloads` and **double-click**, or Applications → **Install downloaded package** |
| Volume / sound | Top-panel speaker icon, or desktop **Volume Control** (`pavucontrol`) |
| Terminal reinstall helper | `~/bin/install-linux-editor.sh ~/Downloads/cursor*.deb` |

If **Package Manager** won’t reopen after a crash: open it again (the launcher clears a stuck Synaptic), or from Terminal run `doombox-synaptic`.

Manual equivalent:

```bash
sudo apt-get update
sudo apt-get install -y ~/Downloads/code_*.deb
```

**Everyday apps baked into the image:** Cursor, VS Code, Slack (amd64 only — no official arm64 `.deb`), Volume Control + panel speaker, Engrampa (archives), Ristretto (images), Zathura (PDF), screenshots, clipboard history, calculator, htop, mpv. The XFCE wallpaper is the HeyEddi hub canvas (moss + appliance line-art). LibreOffice is **not** included (too heavy for N150); install via Package Manager if needed. Rebuild the webtop image (`compose build remote-desktop` / golden `--pull-remote-desktop`) to refresh vendor app versions. Skip with build-arg `INSTALL_PREBUILT_APPS=0`.

**Selkies sidebar:** the browser chrome **Install apps** section is disabled (`SELKIES_UI_SIDEBAR_SHOW_APPS=false|locked`). It does not work well here — use **Package Manager** / `.deb` install instead.

**Apt / bubblewrap note:** the container mounts a `bwrap` shim so GTK image loaders work. `bubblewrap` is **apt-held** so Package Manager upgrades don’t fight that mount.

**Apt restore (N150-friendly):** syncs on **desktop start**, immediately after each `apt install`, **once per day** (sleeping 24h — ~0 CPU), and when the **desktop stops** (Disable / compose stop). Closing a browser tab is not a stop.

| Path | What |
|------|------|
| `~/cache/apt/extra-packages.txt` | Packages you installed beyond the stock webtop image |
| `~/cache/debs/` + `~/cache/apt-archives/` | `.deb` files for offline/recreate restore |

After a desktop **container recreate**, init reinstalls those extra packages (Cursor, VS Code, anything else you `apt install`’d). Projects stay in `~/workspace`; settings stay in home (`~/.config`).

Does **not** snapshot pip/npm global tools or Flatpaks — apt/debs only for this MVP.

Keep projects in `~/workspace` (persists on the box). Desktop also has `INSTALL-EDITORS.txt` after a container restart.

## Image

Compose builds `heyeddi/doombox-webtop:local` from `lscr.io/linuxserver/webtop:debian-xfce` plus Synaptic, GDebi, and a lean usability pack (`box/images/remote-desktop/Dockerfile`). Golden bake uses `--pull-remote-desktop` to **build** that image (do not `compose pull` the `:local` tag).

If a workstation `.env` still sets `REMOTE_DESKTOP_IMAGE` to `ubuntu-xfce`, remove it so the Debian image is used.

## Resources

Defaults: 2 CPUs, 4GB RAM, 1GB shm (`.env` → `REMOTE_DESKTOP_*`).

## Related

- Compose: `box/compose/services/remote-desktop.yml`
- Backlog: `.heyeddi/docs/product/backlog.md`
