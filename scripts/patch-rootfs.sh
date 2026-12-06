#!/usr/bin/env bash
# Apply QEMU-specific changes to a rootfs image (in place) without mounting it:
#   - copies everything under overlay/ and build/overlay/ (from build-guest.sh)
#     into the image, owned by root
#   - masks the units listed in masked-units.txt
#   - drops [weston] and [qseecomd] from the image's own /etc/early_init.conf:
#     Weston is started by systemd on the ramfb fbdev instead
#     (weston.service.d/qemu.conf); the stock entry dies on the Adreno GPU and
#     races it for the socket. qseecomd needs TrustZone.
# Idempotent. Usage: scripts/patch-rootfs.sh [images/agl_sys.img]
set -euo pipefail
source "$(dirname "$0")/config.sh"

IMG="${1:-$IMG_DIR/agl_sys.img}"
[[ -f "$IMG" ]] || { echo "missing $IMG - run scripts/prepare-images.sh"; exit 1; }
[[ -n "$E2FS" ]] || { echo "e2fsprogs missing"; exit 1; }
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
CMDS="$WORK/cmds"

# early_init.conf: the image's copy minus the [weston] and [qseecomd] blocks
"$DEBUGFS" -R "dump /etc/early_init.conf $WORK/early_init.conf" "$IMG" >/dev/null 2>&1
awk '/^\[(weston|qseecomd)\]/ { skip = 1 } !skip { print } skip && /^<end>/ { skip = 0 }' \
  "$WORK/early_init.conf" | cat -s > "$WORK/early_init.qemu"

mkdirs() {  # emit mkdir for every parent of $1 (errors for existing dirs are ignored)
  local p="" part
  IFS='/' read -ra parts <<<"${1#/}"
  for part in "${parts[@]}"; do
    p="$p/$part"
    echo "mkdir $p"
  done
}

put() {  # put <host-file> <guest-path> <octal-mode>
  local src="$1" dst="$2" mode="$3"
  mkdirs "$(dirname "$dst")"
  echo "rm $dst"
  echo "write $src $dst"
  echo "set_inode_field $dst mode 0100$mode"
  echo "set_inode_field $dst uid 0"
  echo "set_inode_field $dst gid 0"
}

{
  # Overlay files
  for root in "$REPO_DIR/overlay" "$BUILD_DIR/overlay"; do
    [[ -d "$root" ]] || continue
    while IFS= read -r -d '' f; do
      rel="${f#"$root"}"
      mode=644; [[ -x "$f" ]] && mode=755
      put "$f" "$rel" "$mode"
    done < <(find "$root" -type f ! -name .DS_Store -print0)
  done

  [[ -s "$WORK/early_init.qemu" ]] && put "$WORK/early_init.qemu" /etc/early_init.conf 644

  # Masked units (symlink to /dev/null)
  mkdirs /etc/systemd/system
  while read -r unit _; do
    [[ -z "$unit" || "$unit" == \#* ]] && continue
    echo "rm /etc/systemd/system/$unit"
    echo "symlink /etc/systemd/system/$unit /dev/null"
  done < "$REPO_DIR/scripts/masked-units.txt"

} > "$CMDS"

"$DEBUGFS" -w -f "$CMDS" "$IMG" 2>&1 \
  | grep -vE '^debugfs[: ]|^ext2fs_mkdir2: |^mkdir: Ext2 directory already exists|File not found by ext2_lookup|^Allocated inode' || true
echo "  agl_sys: patched ($(grep -c '^write ' "$CMDS") files, $(grep -c '^symlink ' "$CMDS") masks)"
