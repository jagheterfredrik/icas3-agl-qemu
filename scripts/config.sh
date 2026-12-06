# Shared settings for the AGL-in-QEMU scripts. Sourced, not executed.
# shellcheck shell=bash disable=SC2034  # variables are used by the scripts that source this

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Firmware, staged by import-firmware.sh from your own 3G8919360BL.zip.
# Nothing under firmware/, images/ or build/ is ever committed.
FW_ROOT="${FW_ROOT:-$REPO_DIR/firmware}"
FW_DIR="${FW_DIR:-$FW_ROOT/3G8919360BL}"
KERNEL="${KERNEL:-$FW_ROOT/vm-boot/linux.img}"
VARIANT="${VARIANT:-$(cat "$FW_ROOT/variant" 2>/dev/null || echo vw_eu)}"  # agl-vw_hmi / agl-user_storage variant

# Generated files
IMG_DIR="${IMG_DIR:-$REPO_DIR/images}"
BUILD_DIR="$REPO_DIR/build"

# e2fsprogs: Homebrew's keg-only copy on macOS, the system one on Linux
find_e2fs() {
  local p
  for p in "${E2FS:-}" "$(brew --prefix e2fsprogs 2>/dev/null)/sbin" /opt/homebrew/opt/e2fsprogs/sbin \
           /usr/local/opt/e2fsprogs/sbin /sbin /usr/sbin; do
    [[ -n "$p" && -x "$p/debugfs" && -x "$p/mke2fs" ]] && { echo "$p"; return; }
  done
}
E2FS="$(find_e2fs)"
DEBUGFS="${E2FS:+$E2FS/}debugfs"
MKE2FS="${E2FS:+$E2FS/}mke2fs"

# Copy-on-write copy where the filesystem can (APFS, btrfs, XFS), a plain copy elsewhere
clone_file() {
  if [[ "$(uname)" == Darwin ]]; then cp -c "$1" "$2"; else cp --reflink=auto "$1" "$2"; fi
}

# Disk order matters: the guest fstab and units hard-code /dev/vdX, which in QVM
# follow the vdev load addresses (lowest first). Keep this list in that order.
#   name           guest dev  source
DISKS=(
  "agl_sys        vda  rootfs"
  "agl1_firmware  vdb  NON-HLOS.bin"
  "agl_userdata   vdc  blank:ext4:2048"
  "agl_persist    vdd  blank:ext4:256"
  "agl_misc       vde  blank:vfat:64"
  "lge_custom     vdf  agl-lge_custom.ext4.sparse"
  "bt             vdg  blank:ext4:128"
  "log            vdh  blank:ext4:512"
  "navigation     vdi  blank:ext4:256"
  "radio          vdj  blank:ext4:256"
  "speech         vdk  agl-speech.ext4.sparse"
  "swup           vdl  blank:ext4:256"
  "vw_hmi         vdm  agl-vw_hmi.ext4.sparse.$VARIANT"
  "user_storage   vdn  agl-user_storage.ext4.sparse.$VARIANT"
  "webengine      vdo  blank:ext4:512"
  "devinfo        vdp  blank:ext4:16"
)
