# icas3-agl-qemu

Boot the Linux side of the Volkswagen **ICAS3** infotainment unit (MEB:
ID.3, ID.4, ...) in QEMU, up to the stock VW HMI on screen,
with mouse-as-touch, simulated vehicle data and a Java debugger attached.

On the car, AGL Linux runs as a virtual machine under QNX's hypervisor on a
Qualcomm SoC. This project replaces what QNX and the hardware provide
(display, GPU, MCU link, the other ECUs' services) with QEMU's `virt`
machine, a small framebuffer driver, software OpenGL and an RSI mockup, and
boots the firmware's own kernel and root filesystem.

![The stock VW HMI's first-run screen in QEMU](docs/assets/welcome.png)

> **No firmware is included.** You need your own copy of software release
> 1751 (`3G8919360BL.zip`). The scripts take what they need from it and build
> everything locally; see [docs/SETUP.md](docs/SETUP.md).

## Quick start

```bash
brew install qemu e2fsprogs simg2img dtc openjdk   # + Apple `container`, Docker or Podman
./setup.sh /path/to/3G8919360BL.zip
./run.sh --hvf --ivi
```

The home screen comes up about 10 s after the serial console's login prompt.
Click to tap, drag to swipe, Ctrl-A X in the terminal to quit.

## What works
- Full systemd boot of AGL with the firmware's own kernel (4.4.162) and
  rootfs; units that need missing hardware are masked
- The VW HMI (Java, Azul JVM) with its home screen and app menu; climate,
  vehicle and charging data come from an RSI mockup
- Touch from the mouse, a serial root console, JDWP on `127.0.0.1:8000`
- Native HMI apps loaded live over JDWP (with the ICAS3 Car-App SDK)

## What doesn't
- Radio, media, phone, navigation, speech: their services need hardware or
  other ECUs, so their tiles show placeholders
- Multi-touch and hardware keys
- Anything under TCG is slow; use `--hvf` (macOS) or `--kvm` (arm64 Linux)
- Only release 1751 / variant `vw_eu` has been tried

## Layout

| Path | Contents |
|---|---|
| `setup.sh`, `run.sh` | set up everything from the firmware zip; boot |
| `scripts/` | firmware import, disk images, rootfs patching, guest build, QEMU launch |
| `kernel/` | initcall stubs for the 1751 kernel, Qualcomm DT stubs, kernel config for module builds |
| `modules/` | `agl_ramfb`: fbdev driver for QEMU's ramfb (GPL-2.0) |
| `userspace/` | GBM stub for Weston, touch agent for the HMI |
| `overlay/` | files written into the guest rootfs: systemd drop-ins, startup helpers, mockup data |
| `mockup/fixtures/` | simulated vehicle data (from the ICAS3 Car-App SDK emulator) |
| `tools/` | QNX6 extractor, kernel patcher, Mesa fetcher, JDWP helpers |
| `docs/` | [setup](docs/SETUP.md), [how it works](docs/HOW-IT-WORKS.md) |
| `firmware/`, `images/`, `build/` | created locally, never committed |

## Legal

This is an independent research and interoperability project. It is not
affiliated with, authorized or endorsed by Volkswagen AG, LG Electronics,
Qualcomm or any of their affiliates. Product names and trademarks belong to
their owners and are used only to say what this works with.

The repository contains only original code and data and the hashes of the
firmware files it expects; the screenshot shows the firmware's own UI running
in the emulator. It doesn't contain, download or link to any
firmware. Use it with software you are entitled to use. Don't run anything
from here on a car you drive.

Licensed under the MIT License ([LICENSE](LICENSE)), except
`modules/agl_ramfb`, which is GPL-2.0 like the kernel it is loaded into.
