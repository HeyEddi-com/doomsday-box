#!/usr/bin/env bash
# sanitize-golden-image.sh on a small partitioned ext4 image (no root needed).
set -euo pipefail
BOX="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PATH="${PATH}:/usr/sbin:/sbin"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

mkdir -p "${work}/root/etc" "${work}/root/var/lib/cloud/instances/lab"
printf 'root:$6$abc$def:20000:0:99999:7:::\ndaemon:*:20000:0:99999:7:::\nempty::20000:0:99999:7:::\n' \
  >"${work}/root/etc/shadow"
cp "${work}/root/etc/shadow" "${work}/root/etc/shadow-"
echo 'root:doombox' >"${work}/root/var/lib/cloud/instances/lab/user-data.txt"

truncate -s 64M "${work}/disk.img"
printf 'label: gpt\nstart=2048, type=linux\n' | sfdisk -q "${work}/disk.img"
mkfs.ext4 -q -F -d "${work}/root" -E offset=1048576 "${work}/disk.img" 60000k

# A lab VM that was killed leaves the journal marked as needing recovery.
debugfs -w -R "feature needs_recovery" "${work}/disk.img?offset=1048576" >/dev/null 2>&1

"${BOX}/host/scripts/sanitize-golden-image.sh" "${work}/disk.img"

FS="${work}/disk.img?offset=1048576"
read_file() { debugfs -R "cat $1" "${FS}" 2>/dev/null; }
[[ "$(read_file /etc/shadow | cut -d: -f1,2 | tr '\n' ' ')" == 'root:! daemon:* empty:! ' ]] \
  || { echo "FAIL: accounts not locked" >&2; exit 1; }
[[ -z "$(read_file /etc/shadow-)" ]] || { echo "FAIL: shadow- kept" >&2; exit 1; }
[[ -z "$(read_file /var/lib/cloud/instances/lab/user-data.txt)" ]] \
  || { echo "FAIL: user-data kept" >&2; exit 1; }
echo "golden sanitize test: OK"
