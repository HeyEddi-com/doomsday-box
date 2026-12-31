# Engineering decisions

**Last updated:** 2026-08-14

Engineering ADRs: separate from the **Design Decision log** in `.heyeddi/design.md`.

### 2026-08-11: Layered software tests (CI vs hardware)

**Context:** Stage-1 stack needs regression tests for claim security, host bootstrap, and compose integration without requiring N100 hardware on every PR.

**Decision:** Four CI jobs - dashboard (typecheck/build/vitest), API (pytest with isolated temp storage), host container smoke (existing Debian Docker harness), compose smoke (gateway + claim ceremony). Hardware-only checks (mDNS resolve, SSH policy on systemd) stay in `smoke-check.sh` full mode.

**Consequences:** Fast PR feedback (~2-5 min). Factory still runs full `smoke-check.sh` on real hardware per `box/host/GOLDEN.md`. Compose smoke reads claim PIN via `docker exec` because API writes `SETUP_PIN.txt` mode 600.

### 2026-08-11: API secret hashing

**Context:** HeyEddi CI flagged single-round SHA-256 for PIN and admin passwords.

**Decision:** PBKDF2-HMAC-SHA256 with 600,000 iterations; salt per secret in state files.

**Consequences:** Slightly slower login/setup (~sub-second on N100). Invalidates any dev hashes from pre-change builds.

### 2026-08-11: CORS for local-only appliance

**Context:** Starlette rejects `allow_origins=["*"]` with `allow_credentials=True`.

**Decision:** `allow_origin_regex` matching `box.local`, `doomsday.local`, `*.heyeddi.local`, `localhost`, `127.0.0.1`.

**Consequences:** Dashboard session cookies work only from legitimate local origins.

### 2026-08-11: Remote coding MVP = browser desktop, not SSH / code-server

**Context:** Founder needs Cursor on sample boxes via browser; no product SSH for now. Cursor is a desktop app (no VS Code Agent extension; code-server is not Cursor).

**Decision:** First Compose workspace profile is authenticated Kasm-class full desktop (default off, gateway-fronted). code-server and SSH remain later optional modes.

**Consequences:** Higher RAM/CPU budget for the desktop profile than a browser IDE; document Cursor install on the desktop; keep host itself headless.

### 2026-08-13: USB golden image - no per-box SSH

**Context:** Founder will clone many N150s and must not power each one to bootstrap or `compose up`.

**Decision:** Next appliance work is compose-on-boot (systemd) + pre-pulled images + first-boot PIN generalize + bake to `.img.gz` / USB. Debian netinst remains **dev** only. Artifacts stay off git.

**Consequences:** Image is multi-GB (webtop). amd64 and arm64 are separate. First boot must wipe identity so clones do not share claim PINs.

### 2026-08-13: Update strategy - bake offline, manifest confirm, LTS host

**Context:** Founder wants all tested images on the USB for fast offline bring-up, optional later refresh, pinned versions we tested, and conservative OS updates.

**Decision:** Factory bake pre-pulls digests. Runtime updates via HeyEddi channel **manifest** with operator **check + apply** (no silent compose). Debian: unattended security within major only; major via new golden. Canonical doc: `.heyeddi/docs/product/update-strategy.md`.

**Consequences:** USB ≥ 32 GiB; Settings → Updates is a follow-on feature; host Compose on a workstation is not the golden proof path (use QEMU `run-golden-vm.sh`).

### 2026-08-13: Remote compute = Debian + GUI package manager

**Context:** Ubuntu webtop shipped Ubuntu Software / PackageKit, which cannot install `.deb`s in the container (`GDBus`, apt `_apt` sandbox vs `~/Downloads`). Users need a normal way to install Cursor and Debian packages.

**Decision:** Build `heyeddi/doombox-webtop:local` from `linuxserver/webtop:debian-xfce` with **Synaptic** and **GDebi** baked in. Apt sandbox runs as root. Golden `--pull-remote-desktop` **builds** this image (do not `compose pull` the `:local` tag).

**Consequences:** First workstation enable builds the image (network). Existing `ubuntu-xfce` pulls are unused; drop `REMOTE_DESKTOP_IMAGE=…ubuntu-xfce` from `.env`. Rebuild golden VM to pick up the Debian desktop.

### 2026-08-14: Webtop usability pack + sound UI + Synaptic recovery

**Context:** Debian webtop had PulseAudio (sound reached the browser) but no panel speaker / mixer. Synaptic could stick at high CPU and refuse reopen (“Another synaptic is running”). Everyday apps (archives, PDF, screenshots) were missing.

**Decision:** Bake a lean usability pack into `heyeddi/doombox-webtop:local` (pavucontrol, xfce4-pulseaudio-plugin, engrampa, ristretto, zathura, screenshooter, clipman, notifyd, galculator, htop, mpv). Cont-init seeds panel volume + clipboard plugins and a Volume Control desktop icon. Synaptic launcher clears a stuck instance. Hold `bubblewrap` (runtime bwrap shim). Prefer **zathura** over atril (webkit → bubblewrap fights the shim). No LibreOffice in the image. Hide Selkies **Install apps** via `SELKIES_UI_SIDEBAR_SHOW_APPS=false|locked`.

### 2026-08-14: Preinstall Cursor, VS Code, Slack in webtop

**Context:** Founder wants coding + chat apps ready on first remote-desktop enable (golden offline path), not a manual `.deb` download after claim.

**Decision:** At `heyeddi/doombox-webtop` build time, install official `.deb`s: Cursor (golden channel), VS Code (stable), Slack (amd64 only - no official arm64 `.deb`). Patch Electron `.desktop` Exec lines with `--no-sandbox`. Opt out with `INSTALL_PREBUILT_APPS=0`; optional `SLACK_VERSION` pin. Cont-init `40-electron-flags.sh` re-applies sandbox flags after upgrades.

**Consequences:** Larger webtop image (~hundreds of MB); golden bake needs network during the webtop **build**. App versions freeze until the next image rebuild (manifest/update track later).

