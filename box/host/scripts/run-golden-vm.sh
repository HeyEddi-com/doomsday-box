#!/usr/bin/env bash
# Boot a Debian 12 QEMU lab VM that mimics a flashed golden clone.
# Artifacts stay in <repo>/.golden/ (gitignored). Not the factory USB blob.
set -euo pipefail

HOST_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BOX_ROOT="$(cd "${HOST_ROOT}/.." && pwd)"
REPO_ROOT="$(cd "${BOX_ROOT}/.." && pwd)"
GOLDEN_DIR="${DOOMBOX_GOLDEN_DIR:-${REPO_ROOT}/.golden}"

HTTP_PORT="${DOOMBOX_LAB_HTTP_PORT:-18080}"
SERIAL_PORT="${DOOMBOX_LAB_SERIAL_PORT:-18700}"
# Default 4G — 8G often gets the host OOM-killer during guest Docker install.
MEM_MB="${DOOMBOX_LAB_MEM_MB:-4096}"
CPUS="${DOOMBOX_LAB_CPUS:-4}"
DISK_GB="${DOOMBOX_LAB_DISK_GB:-32}"
PULL_REMOTE="${DOOMBOX_PULL_REMOTE:-1}"

DEBIAN_URL="${DOOMBOX_DEBIAN_CLOUD_URL:-https://cloud.debian.org/images/cloud/bookworm/latest/debian-12-genericcloud-amd64.qcow2}"
OVMF_CODE="${DOOMBOX_OVMF_CODE:-/usr/share/edk2/x64/OVMF_CODE.4m.fd}"
OVMF_VARS_SRC="${DOOMBOX_OVMF_VARS:-/usr/share/edk2/x64/OVMF_VARS.4m.fd}"

BASE_IMG="${GOLDEN_DIR}/debian-12-genericcloud-amd64.qcow2"
DISK_IMG="${GOLDEN_DIR}/doombox-lab.qcow2"
OVMF_VARS="${GOLDEN_DIR}/ovmf-vars.fd"
SEED_IMG="${GOLDEN_DIR}/seed-cidata.img"
SERIAL_LOG="${GOLDEN_DIR}/serial.log"
PID_FILE="${GOLDEN_DIR}/qemu.pid"

log() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

die_io_uring() {
  local who="$1"
  cat >&2 <<EOF
ERROR: ${who} failed: QEMU io_uring could not lock memory (this host ulimit -l is $(ulimit -l) kB).

QEMU 11 needs more locked memory than the default 8 MB. The golden disk is fine.

Raise memlock in this shell, then retry:

  sudo prlimit --pid \$\$ --memlock=unlimited:unlimited
  make golden-vm

Or make it permanent (then open a new terminal):

  echo '* soft memlock unlimited
* hard memlock unlimited' | sudo tee /etc/security/limits.d/99-memlock.conf
EOF
  exit 1
}

usage() {
  cat <<EOF
Usage: $0 [--rebuild] [--stop] [--status] [--pin]

  Boot a local UEFI QEMU VM. First run (or --rebuild): Debian 12 + bootstrap
  + compose-on-boot, then simulate a clone (prepare-golden + reboot).
  Later runs reuse the disk and just wait for the hub.

  Hub:    http://127.0.0.1:${HTTP_PORT}/
  Serial: telnet 127.0.0.1 ${SERIAL_PORT}   (lab root password: doombox)

  Builds the Debian webtop image during first provision (DOOMBOX_PULL_REMOTE=0 to skip).

  --rebuild  Wipe the lab disk and provision again
  --stop     Stop the running lab VM
  --status   Print qemu pid / HTTP check
  --pin      Print claim PIN from the running lab (serial)

Artifacts: ${GOLDEN_DIR}
EOF
}

DOCKER_QEMU_NAME="${DOOMBOX_LAB_DOCKER_NAME:-doombox-lab-qemu}"

qemu_running() {
  if docker ps -q -f "name=^/${DOCKER_QEMU_NAME}$" 2>/dev/null | grep -q .; then
    return 0
  fi
  local pid
  [[ -f "${PID_FILE}" ]] || return 1
  pid="$(cat "${PID_FILE}" 2>/dev/null || true)"
  [[ -n "${pid}" ]] || return 1
  kill -0 "${pid}" 2>/dev/null
}

cmd_stop() {
  if docker ps -aq -f "name=^/${DOCKER_QEMU_NAME}$" 2>/dev/null | grep -q .; then
    log "Stopping lab VM container ${DOCKER_QEMU_NAME}"
    docker stop -t 15 "${DOCKER_QEMU_NAME}" >/dev/null 2>&1 || true
    docker rm -f "${DOCKER_QEMU_NAME}" >/dev/null 2>&1 || true
    rm -f "${PID_FILE}"
    return 0
  fi
  if [[ ! -f "${PID_FILE}" ]]; then
    log "Lab VM is not running"
    return 0
  fi
  local pid
  pid="$(cat "${PID_FILE}" 2>/dev/null || true)"
  if [[ -z "${pid}" ]] || ! kill -0 "${pid}" 2>/dev/null; then
    log "Lab VM is not running"
    rm -f "${PID_FILE}"
    return 0
  fi
  log "Stopping lab VM pid ${pid}"
  kill "${pid}" 2>/dev/null || true
  # Give ACPI shutdown time before SIGKILL (avoids qcow2/fs corruption).
  local waited=0
  while (( waited < 15 )); do
    if ! kill -0 "${pid}" 2>/dev/null; then
      rm -f "${PID_FILE}"
      return 0
    fi
    sleep 1
    waited=$((waited + 1))
  done
  if kill -0 "${pid}" 2>/dev/null; then
    log "QEMU still running after ${waited}s — sending SIGKILL"
    kill -9 "${pid}" 2>/dev/null || true
  fi
  rm -f "${PID_FILE}"
}

cmd_status() {
  local pid
  if docker ps -q -f "name=^/${DOCKER_QEMU_NAME}$" 2>/dev/null | grep -q .; then
    log "QEMU running in Docker (${DOCKER_QEMU_NAME})"
  else
    pid="$(cat "${PID_FILE}" 2>/dev/null || true)"
    if [[ -n "${pid}" ]] && kill -0 "${pid}" 2>/dev/null; then
      log "QEMU running pid=${pid}"
    else
      log "QEMU not running"
    fi
  fi
  if curl -fsS -o /dev/null --max-time 3 "http://127.0.0.1:${HTTP_PORT}/api/health"; then
    log "Hub OK  http://127.0.0.1:${HTTP_PORT}/"
  else
    log "Hub not answering yet on :${HTTP_PORT} (stub page does not count)"
  fi
}

# Read claim PIN from the lab guest over the telnet serial console (lab-only).
# Prefer hub /api/status for "already claimed"; serial uses a unique marker so
# leftover "CLAIMED" / "PIN:…" noise in the buffer cannot false-positive.
cmd_pin() {
  qemu_running || die "lab VM is not running — start with: $0"
  python3 - "${SERIAL_PORT}" "${HTTP_PORT}" <<'PY'
import json
import re
import select
import socket
import sys
import time
import urllib.error
import urllib.request

port = int(sys.argv[1])
http_port = sys.argv[2]
hub = f"http://127.0.0.1:{http_port}"


def hub_status():
    try:
        with urllib.request.urlopen(f"{hub}/api/status", timeout=3) as resp:
            return json.load(resp)
    except (urllib.error.URLError, TimeoutError, json.JSONDecodeError, OSError):
        return None


def interact(sock, wait=0.5):
    end = time.time() + wait
    buf = b""
    while time.time() < end:
        r, _, _ = select.select([sock], [], [], 0.2)
        if not r:
            continue
        data = sock.recv(8192)
        if not data:
            break
        i, out = 0, bytearray()
        while i < len(data):
            if data[i] == 255 and i + 1 < len(data):
                cmd = data[i + 1]
                if cmd in (251, 252, 253, 254) and i + 2 < len(data):
                    opt = data[i + 2]
                    resp = bytes([255, 252 if cmd == 251 else 254 if cmd == 253 else 252, opt])
                    try:
                        sock.sendall(resp)
                    except OSError:
                        pass
                    i += 3
                    continue
                i += 2
                continue
            out.append(data[i])
            i += 1
        buf += bytes(out)
        end = max(end, time.time() + 0.25)
    return buf


status = hub_status()
if status and status.get("setup_complete"):
    print("=== DoomBox claim PIN (golden lab) ===")
    print("Already claimed — SETUP_PIN was consumed.")
    print(f"Hub: {hub}/")
    print("Reset: make golden-vm-rebuild  (or factory-reset on serial)")
    sys.exit(0)

sock = socket.create_connection(("127.0.0.1", port), 10)
time.sleep(0.3)
interact(sock, 0.8)
sock.sendall(b"\r\n")
time.sleep(0.4)
prompt = interact(sock, 1.2).decode("utf-8", "replace")
if re.search(r"login:", prompt, re.I):
    sock.sendall(b"root\r\n")
    time.sleep(0.5)
    interact(sock, 0.8)
    sock.sendall(b"doombox\r\n")
    time.sleep(1.0)
    interact(sock, 1.2)
elif re.search(r"Password:", prompt):
    sock.sendall(b"doombox\r\n")
    time.sleep(1.0)
    interact(sock, 1.2)

# Run a base64-wrapped guest script so marker strings are not present in the
# typed/echoed line (otherwise we stop reading before the command finishes).
import base64

guest_script = (
    "P=/mnt/storage/compose/SETUP_PIN.txt\n"
    "if [ -r \"$P\" ]; then\n"
    "  printf 'DOOMBOX_PIN_RESULT:%s\\n' \"$(tr -d '\\n\\r' < \"$P\")\"\n"
    "else\n"
    "  printf 'DOOMBOX_PIN_RESULT:MISSING\\n'\n"
    "fi\n"
    "printf '__PIN_DONE__\\n'\n"
)
payload = base64.b64encode(guest_script.encode()).decode("ascii")
sock.sendall(f"echo {payload} | base64 -d | bash\r\n".encode())
deadline = time.time() + 25
allb = b""
while time.time() < deadline:
    chunk = interact(sock, 1.0)
    if chunk:
        allb += chunk
        if b"DOOMBOX_PIN_RESULT:" in allb and b"__PIN_DONE__" in allb:
            if allb.find(b"__PIN_DONE__") > allb.find(b"DOOMBOX_PIN_RESULT:"):
                # Ignore matches that are only inside the base64 blob echo.
                after = allb[allb.find(b"DOOMBOX_PIN_RESULT:") :]
                if b"__PIN_DONE__" in after:
                    break
sock.close()
text = allb.decode("utf-8", "replace")
clean = re.sub(r"\x1b\[[^\x1b]*?[A-Za-z]", "", text).replace("\r", "")
body = clean
if "__PIN_DONE__" in clean:
    # Take the segment after the last RESULT that precedes DONE.
    idx = clean.rfind("DOOMBOX_PIN_RESULT:")
    if idx >= 0:
        body = clean[idx:]
        body = body.split("__PIN_DONE__", 1)[0]
markers = list(re.finditer(r"DOOMBOX_PIN_RESULT:([A-Z0-9]+)", body))
result = markers[-1].group(1) if markers else ""

if result == "MISSING" or not result:
    if status and status.get("claim_required") and status.get("setup_open"):
        print("ERROR: hub is open for claim but SETUP_PIN.txt is missing on the guest.", file=sys.stderr)
        print("Wait for API mint, or: make golden-vm-rebuild", file=sys.stderr)
    else:
        print("ERROR: could not read claim PIN (stack not ready?)", file=sys.stderr)
    print(clean[-800:], file=sys.stderr)
    sys.exit(1)

print("=== DoomBox claim PIN (golden lab) ===")
print(f"PIN: {result}")
print()
print(f"UI:  {hub}/setup")
print("Keep this private — anyone with this code can claim the lab box.")
PY
}

ensure_tools() {
  command -v qemu-system-x86_64 >/dev/null || die "qemu-system-x86_64 required"
  command -v qemu-img >/dev/null || die "qemu-img required"
  command -v mkfs.vfat >/dev/null || die "mkfs.vfat required"
  command -v mcopy >/dev/null || die "mcopy (mtools) required"
  [[ -r "${OVMF_CODE}" ]] || die "OVMF code missing: ${OVMF_CODE}"
  [[ -r "${OVMF_VARS_SRC}" ]] || die "OVMF vars missing: ${OVMF_VARS_SRC}"
  [[ -e /dev/kvm ]] || die "/dev/kvm missing — enable KVM"
}

ensure_base_image() {
  install -d -m 0755 "${GOLDEN_DIR}"
  if [[ -f "${BASE_IMG}" && -s "${BASE_IMG}" ]]; then
    log "Debian cloud image present ($(du -h "${BASE_IMG}" | awk '{print $1}'))"
    return 0
  fi
  log "Downloading Debian 12 genericcloud amd64"
  curl -fL --retry 3 --continue-at - -o "${BASE_IMG}.partial" "${DEBIAN_URL}"
  mv -f "${BASE_IMG}.partial" "${BASE_IMG}"
}

write_seed_disk() {
  local seed="${GOLDEN_DIR}/seed"
  rm -rf "${seed}"
  install -d -m 0755 "${seed}"

  cat >"${seed}/meta-data" <<'EOF'
instance-id: doombox-lab-001
local-hostname: box
EOF

  cat >"${seed}/user-data" <<'EOF'
#cloud-config
hostname: box
fqdn: box.local
manage_etc_hosts: true
ssh_pwauth: true
disable_root: false
chpasswd:
  expire: false
  list: |
    root:doombox
runcmd:
  - [ bash, -lc, "mkdir -p /mnt/cidata; mount /dev/disk/by-label/CIDATA /mnt/cidata 2>/dev/null || mount /dev/disk/by-label/cidata /mnt/cidata; exec bash /mnt/cidata/provision.sh" ]
EOF

  cat >"${seed}/provision.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exec > >(tee -a /var/log/doombox-lab-provision.log /dev/console) 2>&1
MARKER=/var/lib/doombox/lab-provision.done
if [[ -f "${MARKER}" ]]; then
  echo "==> lab provision already done; skipping"
  exit 0
fi
echo "==> doombox lab provision start $(date -u +%Y-%m-%dT%H:%M:%SZ)"
mkdir -p /mnt/cidata /opt/doombox /mnt/storage /var/lib/doombox
if ! mountpoint -q /mnt/cidata; then
  mount /dev/disk/by-label/CIDATA /mnt/cidata 2>/dev/null || mount /dev/disk/by-label/cidata /mnt/cidata
fi
tar -xzf /mnt/cidata/box.tar.gz -C /opt/doombox
export DEBIAN_FRONTEND=noninteractive
cd /opt/doombox/host
./scripts/bootstrap.sh
./scripts/enable-compose-stack.sh
printf 'PREPARE\n' | /usr/local/sbin/doombox-prepare-golden
date -u +%Y-%m-%dT%H:%M:%SZ > "${MARKER}"
echo "==> doombox lab provision done; rebooting into clone first-boot"
sync
systemctl reboot
EOF
  chmod 0755 "${seed}/provision.sh"
  if [[ "${PULL_REMOTE}" == "1" ]]; then
    sed -i 's|./scripts/enable-compose-stack.sh|./scripts/enable-compose-stack.sh --pull-remote-desktop|' \
      "${seed}/provision.sh"
  fi

  log "Packing box/ into cidata disk (no node_modules / .venv)"
  tar -czf "${seed}/box.tar.gz" \
    --exclude=node_modules \
    --exclude=.venv \
    --exclude=dist \
    --exclude=__pycache__ \
    --exclude='.env' \
    --exclude='*.pyc' \
    -C "${BOX_ROOT}" .

  local fat_mb
  fat_mb="$(du -sm "${seed}" | awk '{print $1 + 16}')"
  rm -f "${SEED_IMG}"
  # QEMU 11 qemu-img create uses io_uring and fails when RLIMIT_MEMLOCK is small
  # ("Cannot allocate memory"). A raw cidata image does not need qemu-img.
  truncate -s "${fat_mb}M" "${SEED_IMG}"
  mkfs.vfat -n CIDATA "${SEED_IMG}"
  mcopy -oi "${SEED_IMG}" "${seed}/user-data" ::user-data
  mcopy -oi "${SEED_IMG}" "${seed}/meta-data" ::meta-data
  mcopy -oi "${SEED_IMG}" "${seed}/provision.sh" ::provision.sh
  mcopy -oi "${SEED_IMG}" "${seed}/box.tar.gz" ::box.tar.gz
  local label="CIDATA"
  if command -v dosfslabel >/dev/null 2>&1; then
    label="$(dosfslabel "${SEED_IMG}" 2>/dev/null || echo CIDATA)"
  fi
  log "cidata disk $(du -h "${SEED_IMG}" | awk '{print $1}') label=${label}"
}

prepare_disk() {
  if [[ -f "${DISK_IMG}" ]]; then
    log "Reusing ${DISK_IMG} (pass --rebuild to wipe)"
    return 0
  fi
  log "Creating ${DISK_GB}G lab disk from Debian cloud image"
  # QEMU 11 qemu-img always init io_uring and fails when RLIMIT_MEMLOCK is ~8MB.
  # Prefer host qemu-img; on ENOMEM fall back to Docker with a larger memlock
  # limit (no sudo / no permanent limits.d change required).
  # The backing path is relative so it resolves on the host and in a container.
  local base_name disk_name golden_abs qemu_img_err memlock
  golden_abs="$(cd "${GOLDEN_DIR}" && pwd)"
  base_name="$(basename "${BASE_IMG}")"
  disk_name="$(basename "${DISK_IMG}")"
  memlock=$((256 * 1024 * 1024))
  qemu_img_err="$(mktemp)"
  if qemu-img create -f qcow2 -F qcow2 -b "${base_name}" "${DISK_IMG}" "${DISK_GB}G" 2>"${qemu_img_err}"; then
    rm -f "${qemu_img_err}"
  elif grep -qi 'io_uring\|Cannot allocate memory' "${qemu_img_err}" \
    && command -v docker >/dev/null 2>&1; then
    log "Host qemu-img hit memlock; creating disk via Docker"
    rm -f "${DISK_IMG}" "${qemu_img_err}"
    docker run --rm --platform linux/amd64 --ulimit "memlock=${memlock}:${memlock}" \
      -v "${golden_abs}:/g" \
      -w /g \
      docker.io/library/alpine:3.20 \
      sh -c "apk add --no-cache qemu-img >/dev/null && qemu-img create -f qcow2 -F qcow2 -b ${base_name} ${disk_name} ${DISK_GB}G" \
      || die "Docker qemu-img create failed"
  else
    cat "${qemu_img_err}" >&2 || true
    rm -f "${qemu_img_err}"
    die_io_uring "qemu-img create"
  fi
  cp -f "${OVMF_VARS_SRC}" "${OVMF_VARS}"
}

boot_vm_docker() {
  # Host QEMU 11 needs unlimited memlock for io_uring. Docker can set that
  # without sudo when the user is in the docker group.
  command -v docker >/dev/null || die "docker required for QEMU memlock fallback"
  [[ -e /dev/kvm ]] || die "/dev/kvm missing — need KVM for the lab VM"
  local golden_abs disk_name seed_name vars_name
  golden_abs="$(cd "${GOLDEN_DIR}" && pwd)"
  disk_name="$(basename "${DISK_IMG}")"
  seed_name="$(basename "${SEED_IMG}")"
  vars_name="$(basename "${OVMF_VARS}")"
  docker rm -f "${DOCKER_QEMU_NAME}" >/dev/null 2>&1 || true
  log "Starting QEMU via Docker (raised memlock + KVM)"
  # Guest RAM plus 512 MiB for QEMU itself, in bytes.
  local memlock=$(((MEM_MB + 512) * 1024 * 1024))
  # Install qemu once per container start (Alpine package is small vs webtop).
  docker run -d --platform linux/amd64 --name "${DOCKER_QEMU_NAME}" \
    --ulimit "memlock=${memlock}:${memlock}" \
    --device /dev/kvm \
    --network host \
    -v "${golden_abs}:/g" \
    -v "${OVMF_CODE}:/ovmf/OVMF_CODE.fd:ro" \
    docker.io/library/alpine:3.20 \
    sh -c "apk add --no-cache qemu-system-x86_64 >/dev/null && exec qemu-system-x86_64 \
      -name doombox-lab \
      -machine q35,accel=kvm,smm=off \
      -cpu host \
      -smp ${CPUS} \
      -m ${MEM_MB} \
      -drive if=pflash,format=raw,readonly=on,file=/ovmf/OVMF_CODE.fd,aio=threads \
      -drive if=pflash,format=raw,file=/g/${vars_name},aio=threads \
      -drive if=none,id=sysdisk,file=/g/${disk_name},format=qcow2,cache=writeback,discard=unmap,aio=threads \
      -device virtio-blk-pci,drive=sysdisk,bootindex=1 \
      -drive if=none,id=cidata,file=/g/${seed_name},format=raw,readonly=on,aio=threads \
      -device virtio-blk-pci,drive=cidata \
      -smbios type=1,serial=ds=nocloud \
      -netdev user,id=net0,hostfwd=tcp:127.0.0.1:${HTTP_PORT}-:80 \
      -device virtio-net-pci,netdev=net0 \
      -device virtio-rng-pci \
      -display none \
      -chardev socket,id=serial0,host=127.0.0.1,port=${SERIAL_PORT},server=on,wait=off,telnet=on,logfile=/g/serial.log,logappend=on \
      -serial chardev:serial0" \
    || die "Docker QEMU failed to start"
  local cpid
  cpid="$(docker inspect -f '{{.State.Pid}}' "${DOCKER_QEMU_NAME}" 2>/dev/null || true)"
  [[ -n "${cpid}" && "${cpid}" != "0" ]] || die "Docker QEMU container has no pid"
  printf '%s\n' "${cpid}" >"${PID_FILE}"
  sleep 2
  if ! docker ps -q -f "name=^/${DOCKER_QEMU_NAME}$" | grep -q .; then
    docker logs "${DOCKER_QEMU_NAME}" >&2 || true
    die "Docker QEMU exited immediately — see logs above"
  fi
}

boot_vm() {
  if qemu_running; then
    log "Lab VM already running pid=$(cat "${PID_FILE}" 2>/dev/null || echo docker)"
    return 0
  fi
  [[ -f "${OVMF_VARS}" ]] || cp -f "${OVMF_VARS_SRC}" "${OVMF_VARS}"
  : >"${SERIAL_LOG}"
  log "Starting QEMU (KVM, UEFI, ${CPUS} cpu, ${MEM_MB} MiB)"
  log "HTTP  http://127.0.0.1:${HTTP_PORT}/"
  log "Serial telnet 127.0.0.1 ${SERIAL_PORT}  (root / doombox)"
  local qemu_err
  qemu_err="$(mktemp)"
  if qemu-system-x86_64 \
    -name doombox-lab \
    -machine q35,accel=kvm,smm=off \
    -cpu host \
    -smp "${CPUS}" \
    -m "${MEM_MB}" \
    -drive if=pflash,format=raw,readonly=on,file="${OVMF_CODE}",aio=threads \
    -drive if=pflash,format=raw,file="${OVMF_VARS}",aio=threads \
    -drive if=none,id=sysdisk,file="${DISK_IMG}",format=qcow2,cache=writeback,discard=unmap,aio=threads \
    -device virtio-blk-pci,drive=sysdisk,bootindex=1 \
    -drive if=none,id=cidata,file="${SEED_IMG}",format=raw,readonly=on,aio=threads \
    -device virtio-blk-pci,drive=cidata \
    -smbios type=1,serial=ds=nocloud \
    -netdev "user,id=net0,hostfwd=tcp:127.0.0.1:${HTTP_PORT}-:80" \
    -device virtio-net-pci,netdev=net0 \
    -device virtio-rng-pci \
    -display none \
    -chardev "socket,id=serial0,host=127.0.0.1,port=${SERIAL_PORT},server=on,wait=off,telnet=on,logfile=${SERIAL_LOG},logappend=on" \
    -serial chardev:serial0 \
    -pidfile "${PID_FILE}" \
    -daemonize 2>"${qemu_err}"; then
    rm -f "${qemu_err}"
    return 0
  fi
  if grep -q io_uring "${qemu_err}"; then
    cat "${qemu_err}" >&2
    rm -f "${qemu_err}"
    log "Host QEMU hit memlock/io_uring — falling back to Docker+KVM"
    boot_vm_docker
    return 0
  fi
  cat "${qemu_err}" >&2
  rm -f "${qemu_err}"
  die "QEMU failed to start"
}

serial_has() {
  local needle="$1"
  [[ -f "${SERIAL_LOG}" ]] || return 1
  grep -F -q "${needle}" "${SERIAL_LOG}" 2>/dev/null
}

# Print each serial milestone once so `make golden-vm-rebuild` shows progress
# without needing a second `tail -f .golden/serial.log`.
report_serial_milestones() {
  local elapsed="$1"
  local needle label key i
  local -a needles=(
    "Booting \`Debian GNU/Linux'"
    "doombox lab provision start"
    "Building and starting compose stack"
    "Image heyeddi/doombox-api:local Building"
    "Image heyeddi/doombox-dashboard:local Built"
    "Gateway up"
    "Building remote-desktop image"
    "heyeddi/doombox-webtop:local Built"
    "doombox-prepare-golden"
    "lab provision done"
    "doombox-first-boot"
  )
  local -a labels=(
    "guest booting Debian"
    "lab provision started"
    "building compose stack (api/dashboard)"
    "building API image (downloads docker CLI — can be slow)"
    "dashboard image built"
    "compose gateway up (pre-clone)"
    "building Debian webtop (Synaptic) — slow"
    "Debian webtop image built"
    "prepare-golden / clone generalize"
    "lab provision done — rebooting into first-boot"
    "first-boot service running"
  )
  for i in "${!needles[@]}"; do
    needle="${needles[$i]}"
    label="${labels[$i]}"
    key="ms_${i}"
    if [[ -n "${_DOOMBOX_MS_SEEN:-}" && " ${_DOOMBOX_MS_SEEN} " == *" ${key} "* ]]; then
      continue
    fi
    if serial_has "${needle}"; then
      _DOOMBOX_MS_SEEN="${_DOOMBOX_MS_SEEN:-} ${key}"
      log "[${elapsed}s] ${label}"
    fi
  done
}

wait_for_hub() {
  local reuse="${1:-0}"
  local timeout_s="${DOOMBOX_LAB_TIMEOUT_S:-2700}"
  local start now elapsed phase=provision
  local last_heartbeat=0
  _DOOMBOX_MS_SEEN=""
  start="$(date +%s)"
  # First bake: hub answers during enable-compose *before* prepare-golden + reboot.
  # Reuse (`make golden-vm`): skip that wait — provision already ran on this disk.
  if [[ "${reuse}" -eq 1 ]]; then
    phase=post_clone
    timeout_s="${DOOMBOX_LAB_REUSE_TIMEOUT_S:-180}"
    log "Reusing lab disk — waiting up to ${timeout_s}s for hub on :${HTTP_PORT}"
  else
    log "Waiting up to ${timeout_s}s for clone provision + hub on :${HTTP_PORT}"
    log "Progress lines appear below as the guest hits each phase (full log: ${SERIAL_LOG})"
  fi
  while true; do
    now="$(date +%s)"
    elapsed=$((now - start))
    if (( elapsed > timeout_s )); then
      die "timed out after ${elapsed}s (phase=${phase}) — see ${SERIAL_LOG}"
    fi
    if ! qemu_running; then
      die "QEMU exited during provision — see ${SERIAL_LOG} (often host OOM; make caps RAM via GOLDEN_LAB_MEM_MB)"
    fi

    report_serial_milestones "${elapsed}"

    # Fail fast when guest provision dies (do not wait the full timeout).
    if [[ "${phase}" == "provision" ]]; then
      if serial_has "Failed to run module scripts-user" \
        || serial_has "target api: failed to solve" \
        || serial_has "target dashboard: failed to solve"; then
        log "Guest provision failed — last serial errors:"
        grep -E 'ERROR:|failed to solve|curl:|Failed to run module' "${SERIAL_LOG}" 2>/dev/null \
          | tail -n 12 >&2 || true
        die "lab provision failed inside the guest (see ${SERIAL_LOG}). Often a flaky download during API image build — retry: make golden-vm-rebuild"
      fi
    fi

    if [[ "${phase}" == "provision" ]]; then
      if serial_has "lab provision done" || serial_has "lab provision already done"; then
        phase=post_clone
        log "Clone prepare finished after ${elapsed}s — waiting for hub after reboot"
      elif (( elapsed - last_heartbeat >= 60 )); then
        last_heartbeat="${elapsed}"
        log "still provisioning… ${elapsed}s / ${timeout_s}s (API/webtop image builds can take a while)"
      fi
      sleep 8
      continue
    fi

    # Avoid `curl | grep -q` under pipefail (SIGPIPE / flaky false negatives).
    local health
    health="$(curl -fsS --max-time 3 "http://127.0.0.1:${HTTP_PORT}/api/health" 2>/dev/null || true)"
    if [[ "${health}" == *'"ok"'* ]]; then
      log "Hub is up after ${elapsed}s → http://127.0.0.1:${HTTP_PORT}/"
      return 0
    fi
    if (( elapsed - last_heartbeat >= 60 )); then
      last_heartbeat="${elapsed}"
      log "waiting for hub after clone… ${elapsed}s (open ${SERIAL_LOG} if stuck)"
    fi
    sleep 8
  done
}

main() {
  local rebuild=0
  case "${1:-}" in
    -h|--help) usage; exit 0 ;;
    --stop) cmd_stop; exit 0 ;;
    --status) cmd_status; exit 0 ;;
    --pin) cmd_pin; exit 0 ;;
    --rebuild) rebuild=1 ;;
    "") ;;
    *) die "unknown arg: $1" ;;
  esac

  ensure_tools
  local reuse=0
  if [[ "${rebuild}" -eq 1 ]]; then
    cmd_stop
    rm -f "${DISK_IMG}" "${OVMF_VARS}" "${SEED_IMG}" "${GOLDEN_DIR}/seed.iso"
    log "Wiped lab disk"
  elif [[ -f "${DISK_IMG}" ]]; then
    reuse=1
    log "Reusing ${DISK_IMG} — make golden-vm-rebuild to wipe and reprovision"
  fi

  ensure_base_image
  write_seed_disk
  prepare_disk
  boot_vm
  wait_for_hub "${reuse}"
  log "Hub: http://127.0.0.1:${HTTP_PORT}/"
  # Print claim code for the running lab (same as --pin).
  cmd_pin || log "Claim PIN not available yet — try: $0 --pin"
}

main "$@"
