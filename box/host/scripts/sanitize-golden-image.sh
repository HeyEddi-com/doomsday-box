#!/usr/bin/env bash
# Remove lab-only logins from a raw golden image before it is flashed.
# Edits the image file in place with debugfs: no root, loop device or mount.
# The QEMU lab keeps its root password; only the exported copy is changed.
set -euo pipefail

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
log() { printf '==> %s\n' "$*"; }

IMG="${1:-}"
[[ -f "${IMG}" ]] || die "usage: $0 <raw-image>"
export PATH="${PATH}:/usr/sbin:/sbin"
for tool in sfdisk debugfs e2fsck python3; do
  command -v "${tool}" >/dev/null || die "${tool} required"
done

# Start and size (bytes) of the largest partition: the root filesystem.
read -r offset size < <(sfdisk -J "${IMG}" | python3 -c '
import json, sys
table = json.load(sys.stdin)["partitiontable"]
root = max(table["partitions"], key=lambda p: p["size"])
sector = table.get("sectorsize", 512)
print(root["start"] * sector, root["size"] * sector)
')

# Work on a copy of that partition: e2fsck cannot replay a journal through
# "?offset=". The copy sits next to the image, which has room for it.
work="$(mktemp -d -p "$(dirname "${IMG}")" .sanitize.XXXXXX)"
trap 'rm -rf "${work}"' EXIT
FS="${work}/root.fs"
dd if="${IMG}" of="${FS}" bs=1M iflag=skip_bytes,count_bytes skip="${offset}" count="${size}" \
  conv=sparse status=none
truncate -s "${size}" "${FS}"

# Replay the journal first, or a later replay could undo the edits.
rc=0
e2fsck -p "${FS}" >/dev/null || rc=$?
[[ "${rc}" -le 1 ]] || die "filesystem check failed (e2fsck exit ${rc})"

dbg() { debugfs -w -R "$1" "${FS}" 2>/dev/null; }

dbg "dump /etc/shadow ${work}/shadow"
[[ -s "${work}/shadow" ]] || die "cannot read /etc/shadow from the image"
gid="$(dbg "stat /etc/shadow" | sed -n 's/.*Group: *\([0-9]*\).*/\1/p' | head -1)"

# Lock every account that has a usable or empty password.
awk -F: 'BEGIN { OFS = ":" } $2 !~ /^[!*]/ { $2 = "!" } { print }' \
  "${work}/shadow" >"${work}/shadow.new"

dbg "rm /etc/shadow"
dbg "write ${work}/shadow.new /etc/shadow"
dbg "sif /etc/shadow mode 0100640"
dbg "sif /etc/shadow uid 0"
dbg "sif /etc/shadow gid ${gid:-42}"
dbg "rm /etc/shadow-" >/dev/null || true

# cloud-init keeps a copy of the lab user-data, which holds the password.
instances="$(dbg "ls -p /var/lib/cloud/instances" | awk -F/ '$6 != "" && $6 != "." && $6 != ".." { print $6 }')"
for id in ${instances}; do
  for f in user-data.txt user-data.txt.i cloud-config.txt obj.pkl; do
    dbg "rm /var/lib/cloud/instances/${id}/${f}" >/dev/null || true
  done
done

dbg "dump /etc/shadow ${work}/shadow.check"
[[ -s "${work}/shadow.check" ]] || die "/etc/shadow is missing after the edit"
if awk -F: '$2 !~ /^[!*]/ { found = 1 } END { exit !found }' "${work}/shadow.check"; then
  die "an account can still log in with a password"
fi
e2fsck -fn "${FS}" >/dev/null || die "filesystem is not clean after the edit"

# Write back only the blocks that changed, so the image stays sparse.
python3 - "${FS}" "${IMG}" "${offset}" <<'PY'
import sys
fs, img, offset = sys.argv[1], sys.argv[2], int(sys.argv[3])
with open(fs, "rb") as src, open(img, "r+b") as dst:
    position = offset
    while block := src.read(1 << 20):
        dst.seek(position)
        if dst.read(len(block)) != block:
            dst.seek(position)
            dst.write(block)
        position += len(block)
PY
log "Image sanitized: no account has a usable password"
