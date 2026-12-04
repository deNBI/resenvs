#!/bin/bash
# Shrink a disk image (last partition must be ext2/3/4) to a target size.
# Usage: shrink_image.sh <image> <target_gb>   -> prints path of shrunk qcow2
set -euo pipefail

src="$1"
target=$(( $2 * 1024 * 1024 * 1024 ))
out="${src}.shrunk.qcow2"
# work files without spaces, next to the source image
work=$(mktemp -d "$(dirname "$src")/shrink.XXXXXX")
raw="${work}/disk.raw"
part="${work}/root.img"
pt="${work}/table.dump"
trap 'rm -rf "$work"' EXIT

qemu-img convert -O raw "$src" "$raw"

# root = partition with the highest end; all others must lie before it
read -r start_sec start size others_end < <(sfdisk -J "$raw" | python3 -c '
import json, sys
t = json.load(sys.stdin)["partitiontable"]
ss = t.get("sectorsize", 512)
parts = sorted(t["partitions"], key=lambda p: p["start"] + p["size"])
root = parts[-1]
others = max([p["start"] + p["size"] for p in parts[:-1]] or [0])
print(root["start"], root["start"] * ss, root["size"] * ss, others * ss)
')
[ "$others_end" -le "$start" ] || { echo "root partition is not the last one" >&2; exit 1; }

# new root size: up to target minus 1 MiB for GPT backup, aligned to 1 MiB
mib=1048576
new_size=$(( (target - mib - start) / mib * mib ))

if [ "$size" -gt "$new_size" ]; then
  dd if="$raw" of="$part" bs=4M iflag=skip_bytes,count_bytes skip="$start" count="$size" conv=sparse status=none
  fstype=$(blkid -p -o value -s TYPE "$part" || true)
  case "$fstype" in ext2|ext3|ext4) ;; *) echo "unsupported root fs: '${fstype}'" >&2; exit 1 ;; esac
  e2fsck -f -y "$part" >&2 || [ $? -le 1 ]
  resize2fs "$part" "$(( new_size / 1024 ))K" >&2

  sfdisk -d "$raw" \
    | grep -v -e '^last-lba:' -e '^first-lba:' \
    | sed -E "s|(start= *${start_sec}, *size= *)[0-9]+|\1$(( new_size / 512 ))|" > "$pt"

  # drop old root data, then write shrunk fs into the (now sparse) area
  truncate -s "$start" "$raw"
  truncate -s "$target" "$raw"
  dd if="$part" of="$raw" bs=4M oflag=seek_bytes seek="$start" conv=notrunc,sparse status=none
  sfdisk -q "$raw" < "$pt" >&2
else
  sfdisk -d "$raw" | grep -v -e '^last-lba:' -e '^first-lba:' > "$pt"
  qemu-img resize -f raw --shrink "$raw" "$target" >&2
  sfdisk -q "$raw" < "$pt" >&2
fi

qemu-img convert -c -O qcow2 "$raw" "$out"
echo "$out"
