#!/usr/bin/env bash
# Build the guest disk images in $IMG_DIR from the staged firmware
# (scripts/import-firmware.sh).
#   scripts/prepare-images.sh            create missing images, then (re)patch the rootfs
#   scripts/prepare-images.sh --force    recreate everything (wipes guest data disks)
#   scripts/prepare-images.sh --no-patch leave the fresh rootfs unpatched
set -euo pipefail
source "$(dirname "$0")/config.sh"

FORCE=0 PATCH=1
for a in "$@"; do
  case "$a" in
    --force) FORCE=1 ;;
    --no-patch) PATCH=0 ;;
    *) echo "unknown option $a"; exit 1 ;;
  esac
done
[[ -f "$FW_DIR/agl-sysfs-dm-verity.ext4" ]] || { echo "no firmware in $FW_DIR - run scripts/import-firmware.sh first"; exit 1; }

mkdir -p "$IMG_DIR"
command -v simg2img >/dev/null || { echo "simg2img missing (brew install simg2img / apt install android-sdk-libsparse-utils)"; exit 1; }
[[ -n "$E2FS" ]] || { echo "e2fsprogs missing (brew install e2fsprogs / apt install e2fsprogs)"; exit 1; }

make_disk() {
  local name="$1" src="$2" out="$IMG_DIR/$1.img"
  if [[ -e "$out" && $FORCE -eq 0 ]]; then
    echo "  $name: exists"
    return
  fi
  rm -f "$out"
  case "$src" in
    rootfs)
      return ;;  # handled below
    blank:ext4:*)
      local mb="${src##*:}"
      local stage; stage="$(mktemp -d)"
      # /persist/var-lib is bind-mounted over /var/lib by the guest fstab
      [[ "$name" == agl_persist ]] && mkdir -p "$stage/var-lib"
      # Kernel 4.4 can't mount e2fsprogs 1.47 defaults (metadata_csum, orphan_file)
      "$MKE2FS" -q -t ext4 -O ^metadata_csum,^metadata_csum_seed,^orphan_file -L "$name" -d "$stage" -F "$out" "${mb}M"
      rm -rf "$stage"
      echo "  $name: blank ext4 ${mb}M" ;;
    blank:vfat:*)
      python3 "$REPO_DIR/tools/mkfat16.py" "$out" "${src##*:}" "$name"
      echo "  $name: blank vfat ${src##*:}M" ;;
    *.sparse*)
      simg2img "$FW_DIR/$src" "$out"
      echo "  $name: unsparsed $src" ;;
    *)
      clone_file "$FW_DIR/$src" "$out"
      echo "  $name: cloned $src" ;;
  esac
}

echo "Preparing disk images in $IMG_DIR"
for d in "${DISKS[@]}"; do
  read -r name _dev src <<<"$d"
  make_disk "$name" "$src"
done

# Root filesystem: keep a pristine clone, rebuild the patched copy every run so
# patch-rootfs.sh stays idempotent.
if [[ ! -e "$IMG_DIR/agl_sys.orig.img" || $FORCE -eq 1 ]]; then
  rm -f "$IMG_DIR/agl_sys.orig.img"
  clone_file "$FW_DIR/agl-sysfs-dm-verity.ext4" "$IMG_DIR/agl_sys.orig.img"
fi
rm -f "$IMG_DIR/agl_sys.img"
clone_file "$IMG_DIR/agl_sys.orig.img" "$IMG_DIR/agl_sys.img"
echo "  agl_sys: cloned pristine rootfs"

[[ $PATCH -eq 1 ]] && "$REPO_DIR/scripts/patch-rootfs.sh" "$IMG_DIR/agl_sys.img"
echo "Done."
