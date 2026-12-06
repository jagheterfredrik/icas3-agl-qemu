#!/usr/bin/env bash
# Stage the firmware files the emulator needs from your own copy of the ICAS3
# software release 1751 (part number 3G8919360BL).
#
#   scripts/import-firmware.sh <3G8919360BL.zip | unpacked folder> [--variant vw_eu]
#
# From the zip, only the files listed in firmware.sha256 for the chosen variant
# are unpacked (about 9 GB of the 22 GB). From an unpacked folder they are
# symlinked, not copied. Every file is checked against firmware.sha256, so a
# different release is refused instead of half-booting.
#
# Then the kernel (linux.img) is pulled out of the QNX6 vm-boot partition
# (lvm-dm-verity.img.merkle.sparse) into firmware/vm-boot/.
#
# Variants: vw_eu vw_nar vw_jp vw_rdw sk_eu sk_rdw se_eu (VW / Skoda / SEAT-Cupra
# and market). Only vw_eu has been booted.
set -euo pipefail
source "$(dirname "$0")/config.sh"

SRC="" VARIANT_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --variant) VARIANT_ARG="$2"; shift 2 ;;
    -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
    *) [[ -z "$SRC" ]] || { echo "one source only"; exit 1; }; SRC="$1"; shift ;;
  esac
done
[[ -n "$SRC" ]] || { sed -n '2,16p' "$0"; exit 1; }
VARIANT="${VARIANT_ARG:-$VARIANT}"
case "$VARIANT" in vw_eu|vw_nar|vw_jp|vw_rdw|sk_eu|sk_rdw|se_eu) ;; *) echo "unknown variant $VARIANT"; exit 1 ;; esac

need() { command -v "$1" >/dev/null || { echo "missing $1 ($2)"; exit 1; }; }
need simg2img "brew install simg2img / apt install android-sdk-libsparse-utils"
need python3 "python 3.8+"
if command -v sha256sum >/dev/null; then SHA=(sha256sum); else SHA=(shasum -a 256); fi

MANIFEST="$REPO_DIR/firmware.sha256"
# The files this variant needs: the variant-specific ones plus the common ones
FILES=()
while read -r _ name; do
  case "$name" in
    *.zip) ;;
    *.sparse.*) [[ "$name" == *".$VARIANT" ]] && FILES+=("$name") ;;
    *) FILES+=("$name") ;;
  esac
done < <(grep -v '^#' "$MANIFEST" | grep .)

mkdir -p "$FW_DIR"
if [[ -f "$SRC" && "$SRC" == *.zip ]]; then
  need unzip "unzip"
  TOP=3G8919360BL   # the zip's single top-level folder
  echo "Unpacking ${#FILES[@]} files ($VARIANT) from $(basename "$SRC") into $FW_DIR"
  for f in "${FILES[@]}"; do
    if [[ -f "$FW_DIR/$f" && ! -L "$FW_DIR/$f" ]]; then echo "  $f: already there"; continue; fi
    rm -f "$FW_DIR/$f"
    echo "  $f"
    unzip -q -o -j "$SRC" "$TOP/$f" -d "$FW_DIR"
  done
elif [[ -d "$SRC" ]]; then
  DIR="$(cd "$SRC" && pwd)"
  [[ -d "$DIR/3G8919360BL" ]] && DIR="$DIR/3G8919360BL"
  echo "Linking ${#FILES[@]} files ($VARIANT) from $DIR into $FW_DIR"
  for f in "${FILES[@]}"; do
    [[ -f "$DIR/$f" ]] || { echo "  missing $DIR/$f"; exit 1; }
    ln -sfn "$DIR/$f" "$FW_DIR/$f"
  done
else
  echo "$SRC: not a .zip or a folder"; exit 1
fi

echo "Checking SHA-256 (a few minutes for ~9 GB)"
CHECK="$FW_ROOT/.check.sha256"
: > "$CHECK"
for f in "${FILES[@]}"; do
  awk -v n="$f" '$2 == n { print $1 "  " $2 }' "$MANIFEST" >> "$CHECK"
done
if ! (cd "$FW_DIR" && "${SHA[@]}" -c --quiet "$CHECK"); then
  echo "Hash mismatch: this is not the 1751 (3G8919360BL) release the emulator was built for."
  exit 1
fi
rm -f "$CHECK"
echo "$VARIANT" > "$FW_ROOT/variant"

echo "Extracting the kernel from the vm-boot partition"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
simg2img "$FW_DIR/lvm-dm-verity.img.merkle.sparse" "$TMP/vm-boot.qnx6"
rm -rf "$FW_ROOT/vm-boot"
python3 -I "$REPO_DIR/tools/qnx6extract.py" "$TMP/vm-boot.qnx6" -o "$FW_ROOT/vm-boot" >/dev/null
[[ -f "$KERNEL" ]] || { echo "no linux.img in the vm-boot partition"; exit 1; }
echo "  $KERNEL"
[[ -n "${SETUP_RUNNING:-}" ]] || echo "Done. Next: ./setup.sh (or see docs/SETUP.md)"
