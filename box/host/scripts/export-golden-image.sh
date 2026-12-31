#!/usr/bin/env bash
# Convert the QEMU lab qcow2 into a flashable raw disk image (not an ISO).
# Artifacts stay in <repo>/.golden/ (gitignored).
set -euo pipefail

HOST_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BOX_ROOT="$(cd "${HOST_ROOT}/.." && pwd)"
REPO_ROOT="$(cd "${BOX_ROOT}/.." && pwd)"
GOLDEN_DIR="${DOOMBOX_GOLDEN_DIR:-${REPO_ROOT}/.golden}"
DISK_IMG="${GOLDEN_DIR}/doombox-lab.qcow2"
RAW_IMG="${GOLDEN_DIR}/doombox-amd64.img"
RUN_VM="${HOST_ROOT}/scripts/run-golden-vm.sh"

log() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<EOF
Usage: $0 [--gzip] [--flash /dev/sdX --confirm YES]

  Convert the lab VM disk (.qcow2) to a raw disk image you can dd onto a USB
  stick or an N150 NVMe. This is NOT an ISO — it is a GPT/UEFI Debian disk.

  --gzip              Also write ${RAW_IMG}.gz
  --flash DEV         After convert, dd the raw image to DEV (whole disk)
  --confirm YES       Required with --flash

  make golden-export
  make golden-flash USB=/dev/sdX CONFIRM=YES

Stop the lab VM first (this script will stop it). USB must be at least as
large as the lab virtual disk (default 32G). Do not commit the .img to git.

Clone hygiene: on serial, run doombox-prepare-golden, then stop the VM
*without* letting it reboot, then export. Otherwise clones share the lab
claim identity.
EOF
}

FLASH_DEV=""
CONFIRM=""
DO_GZIP=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --gzip) DO_GZIP=1; shift ;;
    --flash) FLASH_DEV="${2:-}"; shift 2 ;;
    --confirm) CONFIRM="${2:-}"; shift 2 ;;
    *) die "unknown arg: $1" ;;
  esac
done

command -v qemu-img >/dev/null || die "qemu-img required"
[[ -f "${DISK_IMG}" ]] || die "no lab disk: ${DISK_IMG} (run make golden-vm first)"

if [[ -n "${FLASH_DEV}" ]]; then
  [[ "${CONFIRM}" == "YES" ]] || die "pass --confirm YES after checking lsblk"
  [[ -b "${FLASH_DEV}" ]] || die "not a block device: ${FLASH_DEV}"
  # Refuse flashing the workstation root disk.
  root_src="$(findmnt -n -o SOURCE / 2>/dev/null || true)"
  if [[ -n "${root_src}" ]]; then
    root_disk="$(lsblk -no PKNAME "${root_src}" 2>/dev/null || true)"
    dev_base="$(basename "${FLASH_DEV}")"
    if [[ -n "${root_disk}" && "${root_disk}" == "${dev_base}" ]]; then
      die "refusing to flash the live root disk (${FLASH_DEV})"
    fi
    if [[ "${root_src}" == "${FLASH_DEV}"* ]]; then
      die "refusing to flash a device that backs / (${root_src})"
    fi
  fi
fi

log "Stopping lab VM if running"
"${RUN_VM}" --stop

log "Lab virtual size:"
qemu-img info "${DISK_IMG}" || die "qemu-img info failed (raise memlock: sudo prlimit --pid \$\$ --memlock=unlimited:unlimited)"

log "Converting qcow2 → raw ${RAW_IMG} (sparse; can take several minutes)"
# Work on a .partial file so an image with lab logins never has the final name.
PARTIAL="${RAW_IMG}.partial"
rm -f "${RAW_IMG}" "${RAW_IMG}.gz" "${PARTIAL}"
if ! qemu-img convert -p -f qcow2 -O raw -S 4k "${DISK_IMG}" "${PARTIAL}"; then
  die "qemu-img convert failed (io_uring/memlock? sudo prlimit --pid \$\$ --memlock=unlimited:unlimited)"
fi
if ! "${HOST_ROOT}/scripts/sanitize-golden-image.sh" "${PARTIAL}"; then
  rm -f "${PARTIAL}"
  die "could not remove lab logins; no image was written"
fi
mv -f "${PARTIAL}" "${RAW_IMG}"
sync
log "Raw image $(du -h "${RAW_IMG}" | awk '{print $1}') on disk, $(qemu-img info "${RAW_IMG}" | awk '/virtual size/{print $3 $4}')"

if [[ "${DO_GZIP}" -eq 1 ]]; then
  log "gzip -1 ${RAW_IMG}.gz"
  gzip -1 -kf "${RAW_IMG}"
  log "Compressed $(du -h "${RAW_IMG}.gz" | awk '{print $1}')"
fi

if [[ -n "${FLASH_DEV}" ]]; then
  log "Flashing ${RAW_IMG} → ${FLASH_DEV}"
  log "This DESTROYS all data on ${FLASH_DEV}"
  lsblk -o NAME,SIZE,MODEL,TRAN,MOUNTPOINT "${FLASH_DEV}"
  sudo dd if="${RAW_IMG}" of="${FLASH_DEV}" bs=64M status=progress conv=fsync,sparse
  sync
  log "Done. Plug the stick into the N150 (or dd this image onto its NVMe)."
  log "First boot mints a new claim PIN only if prepare-golden ran before this export."
else
  log "Flash later with:"
  log "  make golden-flash USB=/dev/sdX CONFIRM=YES"
  log "  # or: sudo dd if=${RAW_IMG} of=/dev/sdX bs=64M status=progress conv=fsync,sparse"
fi
