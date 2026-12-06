#!/usr/bin/env bash
# Boot the ICAS3 AGL guest (1751) in QEMU.
#   ./run.sh                 systemd boot, graphical window + serial on this terminal
#   ./run.sh --nographic     systemd boot, serial only
#   ./run.sh --shell         init=/bin/sh, serial only (rootfs read-only)
#   ./run.sh --ivi           Weston with the car's ivi-shell (needed for the VW HMI)
#   ./run.sh --hvf           Hypervisor.framework (Apple Silicon Macs)
#   ./run.sh --kvm           KVM (arm64 Linux hosts)
# Without --hvf/--kvm the guest runs under TCG: it boots, but the HMI is very slow.
# Extra kernel args: APPEND_EXTRA="systemd.unit=rescue.target" ./run.sh
# Env: WIDTH/HEIGHT (display, default 1560x700), MEM, SMP,
#      QEMU_DISPLAY (default cocoa,show-cursor=on on macOS, gtk elsewhere), QEMU_EXTRA,
#      QEMU_SERIAL (default mon:stdio; e.g. chardev:s0 with a -chardev in QEMU_EXTRA),
#      JDWP_PORT (host port for the HMI's JDWP agent, default 8000)
# Serial console: Ctrl-A X quits, Ctrl-A C toggles the QEMU monitor.
set -euo pipefail
source "$(dirname "$0")/config.sh"

GRAPHICS=1 SHELL_MODE=0 ACCEL=tcg WESTON_SHELL=desktop
for a in "$@"; do
  case "$a" in
    --nographic) GRAPHICS=0 ;;
    --shell)     SHELL_MODE=1 GRAPHICS=0 ;;
    --hvf)       ACCEL=hvf ;;
    --kvm)       ACCEL=kvm ;;
    --ivi)       WESTON_SHELL=ivi ;;
    *) echo "unknown option $a"; exit 1 ;;
  esac
done

WIDTH="${WIDTH:-1560}"
HEIGHT="${HEIGHT:-700}"
MEM="${MEM:-4096}"
SMP="${SMP:-4}"

# Same identity arguments the QNX host passes (services read them from
# /proc/cmdline). Dropped: verity, oops=panic, auto_reboot, systemd.crash_reboot.
CMDLINE="console=ttyAMA0 loglevel=7 user_debug=31 print-fatal-signals=1 \
root=/dev/vda rootfstype=ext4 ro rootflags=noload noatime \
firmware_class.path=/firmware/image/ fsck.repair=yes \
ip=192.168.0.7::192.168.0.2:255.255.255.0::eth0:none swiotlb=5120 \
board_id=D20 variant_id=0x0021 platform_id=0x0000 grade_id=0x0001 \
speaker_id=0x0004 market_id=0x0000 gnss_id=0x0000 brand_id=0x0000 \
tuner_id=0x0083 display_id=0x0003 mac=70:b3:d5:92:7a:81 abt_id=10"
CMDLINE="$CMDLINE qemu.shell=$WESTON_SHELL"
# No RTC in the guest: the host's time and UTC offset, for the clock
# (overlay/usr/lib/qemu/hmi-prework.sh, qemu-clock.sh).
TZ_MIN=$(date +%z | awk '{ s = substr($0, 1, 1) == "-" ? -1 : 1; print s * (substr($0, 2, 2) * 60 + substr($0, 4, 2)) }')
CMDLINE="$CMDLINE qemu.epoch=$(date +%s) qemu.tz=$TZ_MIN"
# Smack stays on for a normal boot: LGE's early_init mounts /run, /persist etc.
# with smackfs* options, which fail without it and take local-fs.target down.
# A bare shell needs it off, though (the rules are only loaded by systemd).
[[ $SHELL_MODE -eq 1 ]] && CMDLINE="$CMDLINE init=/bin/sh security=none"
CMDLINE="$CMDLINE ${APPEND_EXTRA:-}"

[[ -f "$KERNEL" ]] || { echo "missing $KERNEL - run scripts/import-firmware.sh"; exit 1; }
command -v qemu-system-aarch64 >/dev/null || { echo "qemu-system-aarch64 missing"; exit 1; }
command -v dtc >/dev/null || { echo "dtc missing (brew install dtc / apt install device-tree-compiler)"; exit 1; }

# shellcheck disable=SC2054  # the commas are part of QEMU option values
if [[ $ACCEL == hvf || $ACCEL == kvm ]]; then
  MACHINE=(-M virt,gic-version=3 -accel "$ACCEL" -cpu host)
else
  MACHINE=(-M virt,gic-version=3 -accel tcg,thread=multi -cpu cortex-a57)
fi

# Kernel with QVM-only initcalls stubbed out (kernel-stubs.txt)
mkdir -p "$BUILD_DIR"
python3 "$REPO_DIR/tools/patch-kernel.py" "$KERNEL" "$BUILD_DIR/linux-qemu.img" "$REPO_DIR/kernel/kernel-stubs.txt"

ARGS=("${MACHINE[@]}" -smp "$SMP" -m "$MEM"
      -kernel "$BUILD_DIR/linux-qemu.img" -append "$CMDLINE")

# Disks in guest /dev/vdX order (see config.sh). QEMU hands virtio-mmio slots
# out top-down and Linux probes bottom-up, so pass them in reverse.
i=0
for ((k=${#DISKS[@]}-1; k>=0; k--)); do
  read -r name _dev _src <<<"${DISKS[$k]}"
  img="$IMG_DIR/$name.img"
  [[ -e "$img" ]] || { echo "missing $img - run ./setup.sh"; exit 1; }
  ARGS+=(-drive "if=none,id=d$i,file=$img,format=raw,cache=writeback"
         -device "virtio-blk-device,drive=d$i")
  i=$((i + 1))
done

# Guest is 192.168.0.7 and expects the QNX host at 192.168.0.2
ARGS+=(-netdev "user,id=n0,net=192.168.0.0/24,host=192.168.0.2,dhcpstart=192.168.0.7,hostfwd=tcp::2222-192.168.0.7:22,hostfwd=tcp:127.0.0.1:${JDWP_PORT:-8000}-192.168.0.7:8000"
       -device "virtio-net-device,netdev=n0,mac=02:7d:fa:01:08:00")

if [[ -z "${QEMU_DISPLAY:-}" ]]; then
  if [[ "$(uname)" == Darwin ]]; then QEMU_DISPLAY="cocoa,show-cursor=on"; else QEMU_DISPLAY="gtk"; fi
fi
if [[ $GRAPHICS -eq 1 ]]; then
  ARGS+=(-device ramfb
         -device qemu-xhci -device usb-kbd -device usb-tablet
         -display "$QEMU_DISPLAY" -serial "${QEMU_SERIAL:-mon:stdio}")
else
  ARGS+=(-nographic -serial "${QEMU_SERIAL:-mon:stdio}")
fi

# Device tree: QEMU's own virt DTB for exactly this configuration, plus the
# Qualcomm nodes the msm kernel can't live without (dts/*.dtsi).
# shellcheck disable=SC2086
qemu-system-aarch64 "${ARGS[@]}" ${QEMU_EXTRA:-} -machine "dumpdtb=$BUILD_DIR/virt.dtb" >/dev/null 2>&1
# Framebuffer for agl_ramfb.ko: last 16 MiB of guest RAM, kept out of the
# kernel's memory map and handed to QEMU's ramfb by the driver.
FB_ADDR=$(( 0x40000000 + (MEM - 16) * 1024 * 1024 ))
{
  dtc -q -I dtb -O dts "$BUILD_DIR/virt.dtb"
  cat "$REPO_DIR"/kernel/dts/*.dtsi
  printf '/ {\n\treserved-memory {\n\t\t#address-cells = <2>;\n\t\t#size-cells = <2>;\n\t\tranges;\n'
  printf '\t\tagl-fb@%x { reg = <0x%x 0x%x 0x0 0x1000000>; no-map; };\n\t};\n' $FB_ADDR $((FB_ADDR >> 32)) $((FB_ADDR & 0xffffffff))
  printf '\tagl-ramfb {\n\t\tcompatible = "qemu,agl-ramfb";\n\t\treg = <0x%x 0x%x 0x0 0x1000000>;\n' $((FB_ADDR >> 32)) $((FB_ADDR & 0xffffffff))
  printf '\t\twidth = <%d>;\n\t\theight = <%d>;\n\t};\n};\n' "$WIDTH" "$HEIGHT"
} > "$BUILD_DIR/agl.dts"
dtc -q -I dts -O dtb -o "$BUILD_DIR/agl.dtb" "$BUILD_DIR/agl.dts"

# QEMU_EXTRA: extra QEMU args, e.g. QEMU_EXTRA="-monitor unix:/tmp/agl-mon,server,nowait"
# shellcheck disable=SC2086
exec qemu-system-aarch64 "${ARGS[@]}" -dtb "$BUILD_DIR/agl.dtb" ${QEMU_EXTRA:-}
