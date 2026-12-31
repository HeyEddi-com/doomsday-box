# Golden appliance image (USB / disk clone)

**Last updated:** 2026-08-13  
**Status:** **active** - bake scripts shipped; QEMU install-flow proof in progress; USB flash next  
**Arches:** separate **amd64** (N100/N150) and **arm64** blobs - same scripts  
**Do not** commit multi-GB `.img` files to git  
**Updates:** see `.heyeddi/docs/product/update-strategy.md` (baked digests + optional manifest apply)

## Goal (locked)

Flash a USB (or clone a disk) → write to the PC → **plug in power** → hub is reachable at `http://box.local`. Founder does **not** SSH in, does **not** run `bootstrap.sh`, does **not** `docker compose up` on each unit.

**All** runtime images for the core hub + remote-desktop profile are **pre-built** into the golden (offline first boot). Desktop stays **off** until claimed + enabled in Settings (lean N150). The webtop image bakes **Cursor**, **VS Code**, and **Slack** (amd64) so first desktop enable does not need a live download of those apps. Later updates are operator-confirmed via a HeyEddi release manifest - not floating upstream tags.

## Size (planning)

| Item | Rough / measured (2026-08-13 QEMU lab) |
|------|----------------------------------------|
| Stack images (api + dashboard + nginx + webtop) | ~5.2 GiB docker (`docker system df`) |
| Root filesystem used | **~6.8 GiB** of 32 GiB lab disk |
| Lab qcow on workstation | ~6.2 GiB sparse |
| **USB stick** | **≥ 16 GiB** possible for content; **≥ 32 GiB** if flashing a full 32G raw disk image without sparsify |
| Compressed `.img.gz` | measure after bake |

Dev host Compose on the workstation (`GATEWAY_HTTP_PORT` in `box/.env`, here `:8089`) is **not** the golden path. The install-to-machine lab is **QEMU** (`run-golden-vm.sh` → `:18080`).

Claim PIN helpers (do not mix hubs):

| Target | Hub | Make |
|--------|-----|------|
| QEMU golden lab | `http://127.0.0.1:18080/setup` | `make golden-vm-pin` |
| Host Compose | `http://127.0.0.1:${GATEWAY_HTTP_PORT}/setup` | Compose section of `make claim-pin` |
| Both (labeled) | - | `make claim-pin` |

## What must be in the image

| Layer | In the golden |
|-------|----------------|
| Debian 12 (bookworm), UEFI, headless | yes |
| Bootstrap already applied | users, mDNS, Docker, nginx |
| Compose project + `.env` | **`/opt/doombox`** (`box/` tree: `compose/`, `host/`, `.env`) |
| Docker images | **pre-built**: api, dashboard, nginx, Debian webtop (`heyeddi/doombox-webtop:local`) |
| systemd | `doombox-first-boot.service` + `doombox-compose.service` |
| Claim state | **empty** - first boot mints a new PIN |
| sshd | **off** |

## Build once (reference unit or VM)

1. Install Debian 12 + run `box/host/scripts/bootstrap.sh`.  
2. Install the **`box/`** tree at `/opt/doombox` (not the whole monorepo root):

   ```bash
   sudo rsync -a --delete ./box/ /opt/doombox/
   cd /opt/doombox/host
   sudo ./scripts/enable-compose-stack.sh --pull-remote-desktop
   ```

   That builds/starts the core stack, **builds the Debian webtop** (Synaptic/GDebi), points nginx at the gateway, writes `/etc/default/doombox`, and **enables compose on boot**.

3. Prove on this reference: claim → Settings → remote desktop → Cursor (once).  
4. Generalize for imaging (physical console only):

   ```bash
   sudo doombox-prepare-golden   # type PREPARE
   # Power off. Do not reboot into multi-user before imaging.
   ```

5. Image the disk from a **live USB / second machine** (verify device names):

   ```bash
   sudo doombox-bake-golden --device /dev/nvme0n1 \
     --output /mnt/usb/doombox-amd64-$(date +%Y%m%d).img.gz --confirm YES
   ```

   Or equivalent `dd | gzip`. Artifacts stay outside git.

6. Flash clones; first boot runs `doombox-first-boot` (new `machine-id`, SSH host keys, wipe claim leftovers) then `doombox-compose` brings the hub up. Read PIN with `doombox-show-setup-pin` / label export.

## ISO vs USB disk image (locked)

**Do not build an ISO for clones.** A Debian netinst `.iso` is only the **dev** install path (`RUNBOOK.md`).

The clone/USB artifact is a **raw GPT/UEFI disk image** (same layout as the lab qcow / a real N150 NVMe):

| Artifact | Use |
|----------|-----|
| `.iso` | Debian installer (manual bootstrap) - not the product clone |
| `.qcow2` | QEMU lab only (`.golden/doombox-lab.qcow2`) |
| `.img` / `.img.gz` | `dd` onto a USB stick **or** the PC’s NVMe |

USB here is a **disk clone**, not an installer CD. The stick (or NVMe) already contains Debian + Docker + pre-built images + compose-on-boot. Plug in, power on, claim.

```bash
# Same shell that raised memlock:
make golden-export                         # → .golden/doombox-amd64.img
lsblk                                      # pick the stick (whole disk)
make golden-flash USB=/dev/sdX CONFIRM=YES
```

The export locks every account password in the image and removes the cloud-init copy of the lab user-data (`sanitize-golden-image.sh`). The QEMU lab keeps `root` / `doombox` for provisioning; a flashed box has no password login until `doombox-enable-operator`. Images exported before this step still accept the lab password: export them again.

Need **≥ 32 GiB** USB for the current lab disk (32G virtual). For factory clones: on serial run `doombox-prepare-golden`, **stop the VM before it reboots**, then export - otherwise every stick shares the lab claim identity.

## Lab VM (workstation, not a flash stick)

On a machine with KVM (this does **not** replace N150 flash proof). This is a **real UEFI Debian guest** (QEMU/KVM), not the host Docker Compose stack.

```bash
# Clean install flow (bootstrap → compose + build Debian webtop → prepare-golden → reboot → first-boot)
DOOMBOX_PULL_REMOTE=1 ./box/host/scripts/run-golden-vm.sh --rebuild
# hub: http://127.0.0.1:18080/
# serial: telnet 127.0.0.1 18700   (lab root password: doombox)
# then: doombox-show-setup-pin
```

Disk artifacts live in `.golden/` (gitignored). After the hub answers, measure guest disk / `docker system df` over serial to confirm USB sizing before `dd` to a stick.

See **ISO vs USB** above for `make golden-export` / `make golden-flash`. Factory path on real hardware still prefers `doombox-prepare-golden` then `doombox-bake-golden` from a live USB.

## Units & helpers

| Unit / command | Role |
|----------------|------|
| `doombox-first-boot.service` | Oneshot when `/var/lib/doombox/first-boot.done` is missing |
| `doombox-compose.service` | `docker compose up -d` for core stack (no `--build`) |
| `doombox-prepare-golden` | Stop stack, wipe claim, empty machine-id, arm first-boot |
| `doombox-bake-golden` | Safe `dd\|gzip` wrapper (refuses live root disk) |
| `/etc/default/doombox` | `DOOMBOX_BOX_ROOT` (default `/opt/doombox`) |

## Until bake is proven on hardware (dev only)

Debian **netinst USB** + `RUNBOOK.md` + bootstrap. That is **not** the clone path.

## Do not

- Ship Arch/CachyOS as the customer image  
- Require SSH or founder presence to start services  
- Commit `.img` / `.iso` blobs into this repo  
- Reboot the reference unit after `prepare-golden` before imaging (first-boot would mint a PIN into the golden)
