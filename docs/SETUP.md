# Setup

## 1. What you need

**Firmware.** Your own copy of the ICAS3 software release **1751**, part
number **3G8919360BL**, as the archive `3G8919360BL.zip` (14.1 GB, 88 files
under a `3G8919360BL/` folder) or that folder unpacked. This repository
doesn't contain or link to it. `firmware.sha256` lists the files used and
their hashes; other releases (1741, 1771, ...) are refused, because the
kernel patches are tied to this exact kernel build.

**Host.** Developed and tested on an Apple Silicon Mac. An arm64 Linux host
with KVM should work the same way; an x86 host works too but only under TCG,
which is too slow for the HMI. Count on about 30 GB of free disk space
(9 GB of unpacked firmware plus 16 GB of disk images; copy-on-write clones on
APFS/btrfs/XFS keep the real use lower).

**macOS**

```bash
brew install qemu e2fsprogs simg2img dtc openjdk
```

plus a container runtime for the kernel-module build: Apple's
[`container`](https://github.com/apple/container) CLI (macOS 26), or Docker
Desktop, or Podman.

**Debian/Ubuntu**

```bash
sudo apt install qemu-system-arm e2fsprogs android-sdk-libsparse-utils device-tree-compiler \
  default-jdk-headless python3 unzip curl binutils docker.io
```

On x86, the module build also needs arm64 emulation for containers
(`sudo apt install qemu-user-static binfmt-support`).

## 2. Set up

```bash
./setup.sh /path/to/3G8919360BL.zip
```

This runs, in order (each step can also be run on its own):

| Step | Script | Result |
|---|---|---|
| Import | `scripts/import-firmware.sh <zip\|folder> [--variant vw_eu]` | the needed files in `firmware/3G8919360BL/`, SHA-256 checked; `linux.img` from the vm-boot partition in `firmware/vm-boot/` |
| Disks | `scripts/prepare-images.sh` | 16 raw disk images in `images/` (pristine rootfs kept as `agl_sys.orig.img`) |
| Guest build | `scripts/build-guest.sh` | `agl_ramfb.ko` and the GBM stub, built in a container against vanilla Linux 4.4.162 |
| Software GL | `tools/fetch-mesa.sh` | Mesa 18 (llvmpipe) for the HMI from Ubuntu 16.04 arm64, ~33 MB download |
| Touch | `tools/build-hmi-touch.sh` | `hmi-touch.jar`, compiled against the HMI jar in your `vw_hmi` image |
| Mockup | `tools/gen-mockup.py` | vehicle/RSI data for rsi-mockup from `mockup/fixtures/` |
| Patch | `scripts/patch-rootfs.sh` | all of the above written into `images/agl_sys.img` |

Running `./setup.sh` again without arguments rebuilds everything but keeps
the guest's data disks. `scripts/prepare-images.sh --force` starts over from
the pristine images (the guest's settings and data are lost).

**Variant.** The release carries HMI skins and defaults for several brands
and markets: `vw_eu` (default), `vw_nar`, `vw_jp`, `vw_rdw`, `sk_eu`,
`sk_rdw`, `se_eu`. Only `vw_eu` has been tried.

## 3. Run

```bash
./run.sh --hvf --ivi     # macOS on Apple Silicon
./run.sh --kvm --ivi     # arm64 Linux
```

- A QEMU window opens with Weston's screen. The serial console stays in the
  terminal, logged in as root (Ctrl-A X quits QEMU, Ctrl-A C toggles the
  QEMU monitor).
- The HMI draws about 10 s after the login prompt shows up: first the status
  column, then the home screen. A first-run "Welcome" wizard may come up over
  it.
- **Mouse = touch**: click to tap, drag to swipe. Dragging down from the top
  edge opens the control center. Only one finger, no hardware keys.
- Without `--ivi` you get Weston's desktop shell, which is useful when the HMI
  isn't the point.
- `--nographic` keeps only the serial console; `--shell` boots to
  `init=/bin/sh` with the rootfs read-only.

Environment: `WIDTH`/`HEIGHT` (default 1560x700, the car's display), `MEM`
(MiB, default 4096), `SMP` (default 4), `QEMU_DISPLAY`, `QEMU_SERIAL`,
`QEMU_EXTRA` (extra QEMU arguments), `APPEND_EXTRA` (extra kernel arguments),
`JDWP_PORT`.

## 4. Working with the guest

- **HMI log:** `cat /run/qemu-hmi.log` on the serial console. Taps show up as
  `[qemu-touch] down x,y` / `up x,y`.
- **Black screen:** `systemctl status vw-hmi rsi-mockup` and the end of
  `/run/qemu-hmi.log`.
- **Debugger:** the HMI's JVM has a JDWP agent on port 8000, forwarded to
  `127.0.0.1:8000` on the host. `java tools/jdi/Threads.java 127.0.0.1 8000`
  and `tools/jdi/Fields.java` dump threads and fields; any Java debugger can
  attach.
- **SSH:** guest port 22 is forwarded to host port 2222, if an SSH server
  runs in the guest.
- **Like on a car:**
  `APPEND_EXTRA="auto_reboot qemu.jdwp=0" ./run.sh --hvf --ivi`.
  `auto_reboot` lets a failed or hung HMI reboot the guest, and with
  `qemu.jdwp=0` no JDWP agent is added (the Car-App SDK's `native-boot.sh`
  adds its own, on loopback; `hostlink.sh` forwards port 8000 to it).
- **Headless:** `QEMU_DISPLAY=none`, serial on a socket with
  `QEMU_SERIAL=chardev:s0` and a `-chardev socket,id=s0,...` in `QEMU_EXTRA`,
  `screendump shot.png -f png` on the monitor for a screenshot. Taps without
  a window: QMP `input-send-event` with `abs` x/y (0..0x7fff) and a `btn`
  left event.
- **Native HMI apps:** the ICAS3 Car-App SDK (a separate project) can build a
  Java app and load it into the running HMI over JDWP
  (`make native-push-qemu`).

## 5. Changing things

- Files under `overlay/` are copied into the rootfs as they are (owned by
  root, mode 755 if executable on the host). Run `scripts/patch-rootfs.sh`
  after a change; it is idempotent.
- Units to mask go in `scripts/masked-units.txt`.
- Kernel initcalls to stub go in `kernel/kernel-stubs.txt` (see its header).
  Each line carries the instruction it expects to replace, so a wrong kernel is
  refused rather than corrupted.
- Kernel modules go in `modules/<name>/` with a Kbuild `Makefile`;
  `scripts/build-guest.sh` builds every one of them.
