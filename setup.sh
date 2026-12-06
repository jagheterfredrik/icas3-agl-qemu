#!/usr/bin/env bash
# One-shot setup: stage your firmware, build the guest pieces, build the disk
# images and patch the rootfs. Re-running is safe; guest data disks are kept
# (scripts/prepare-images.sh --force recreates them).
#
#   ./setup.sh /path/to/3G8919360BL.zip [--variant vw_eu]   first time
#   ./setup.sh                                               rebuild after changes
set -euo pipefail
cd "$(dirname "$0")"
source scripts/config.sh

if [[ $# -gt 0 ]]; then
  SETUP_RUNNING=1 scripts/import-firmware.sh "$@"
fi
[[ -f "$KERNEL" ]] || { echo "No firmware staged yet: ./setup.sh /path/to/3G8919360BL.zip"; exit 1; }

step() { printf '\n== %s\n' "$*"; }
step "1/6 disk images";              scripts/prepare-images.sh --no-patch
step "2/6 kernel module + GBM stub"; scripts/build-guest.sh
step "3/6 software GL (Mesa)";       tools/fetch-mesa.sh
step "4/6 touch agent";              tools/build-hmi-touch.sh
step "5/6 RSI mockup data";          python3 tools/gen-mockup.py
step "6/6 patch rootfs";             scripts/patch-rootfs.sh
printf '\nReady. Boot with:  ./run.sh --hvf --ivi   (macOS)  or  ./run.sh --kvm --ivi   (arm64 Linux)\n'
