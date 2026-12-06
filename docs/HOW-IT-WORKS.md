# How it works

On the car, AGL Linux runs as a guest of QNX's hypervisor (QVM) on a Qualcomm
SoC, and talks to the QNX host, the GPU, the MCU and other ECUs through
devices that QEMU doesn't have. This page lists what had to change to get from
"kernel panics" to the stock VW HMI on screen and taking touch. Everything is
done from outside the firmware: a patched copy of the kernel image with two
initcalls stubbed (`tools/patch-kernel.py`, `kernel/kernel-stubs.txt`), a
device tree built from QEMU's own plus a few Qualcomm stubs
(`kernel/dts/qcom-stubs.dtsi`), and files written into a copy of the rootfs
(`overlay/`, `build/overlay/`, `scripts/patch-rootfs.sh`). The firmware
images themselves are not modified except for that rootfs copy.

## Boot
- **Kernel.** `linux.img` (4.4.162, LGE/Qualcomm msm tree) boots on QEMU's
  `virt` machine with GICv3. Two initcalls that need QVM are stubbed:
  `shmem_init` (LGE's shared-memory IPC over a QVM device) and
  `push_msg_from_cpu` (MCU IPC over SPI, which oopses every client).
- **Device tree.** `run.sh` dumps QEMU's DTB for the exact configuration and
  appends the Qualcomm nodes the kernel dereferences unconditionally (HAB with
  no channels, the MPM sleep counter, IMEM boot stats) plus a reserved-memory
  framebuffer node.
- **Disks.** 16 virtio-blk disks in the order the guest's fstab expects
  (`scripts/config.sh`), passed in reverse because QEMU assigns virtio-mmio
  slots top-down and Linux probes bottom-up. Partitions that the release
  doesn't ship are created blank.
- **Command line.** The same identity arguments the QNX host passes
  (`board_id`, `variant_id`, ...), without dm-verity, `oops=panic` and
  `auto_reboot`.
- **Display.** `modules/agl_ramfb` is a small fbdev driver for QEMU's `ramfb`
  device, built against vanilla 4.4.162 with the msm `struct fb_info` layout
  fix (`modules/build-in-container.sh`). Weston runs on it with the pixman
  renderer and a stub `libgbm.so` (`userspace/gbm-stub`).
- **Units.** Services that need hardware or the QNX host are masked
  (`scripts/masked-units.txt`); those that would reboot the guest on failure
  get `FailureAction=none` (`*.service.d/qemu-noreboot.conf`).

## The VW HMI
The stock HMI (`vw-hmi.service`) boots and shows its home screen: the left
column (clock, globe, app grid), and the radio, car, sound and phone tiles, in
skin `VW_OIWLarge_Core`.

Each step below was a wall the HMI hit, in this order.

1. **GPU.** `libjopengl_es3.so` links `libEGL_adreno.so` and
   `libGLESv2_adreno.so`. Qualcomm's GSL layer connects to the GPU over HAB
   when they load and `exit()`s the process when that fails.
   `tools/fetch-mesa.sh` puts Mesa 18.0.5 (llvmpipe) from Ubuntu 16.04 arm64
   (same glibc, 2.23) in `/usr/lib/qemu/hmi-gl` under the Adreno names, with
   Mesa's `libwayland-egl` as `libwaylandegl.so.1` and the libraries the guest
   lacks. `libmirclient.so.9` is a stand-in (lazy binding, never called).
2. **GBM.** The HMI preloads LGE's image loader, which links Qualcomm's
   `libgbm.so` (`libImageLoader` → `libNmeSDK` → `libOmxCore`), and that
   brings GSL up too. Weston's GBM stub goes in the same directory.
3. **Library path.** `hmiroot.sh` and `runHMI.sh` have SMACK exec labels
   (`hmi::sub`). The label change at exec makes them secure-exec, and glibc
   drops `LD_LIBRARY_PATH` there, so setting it on the unit does nothing.
   `java` has the same label as `runHMI.sh`, so what `runHMI.sh` exports
   reaches it. `/usr/lib/qemu/hmi-prework.sh` (vw-hmi's ExecStartPre)
   bind-mounts a copy of `runHMI.sh` that prepends the Mesa directory, logs
   to `/run/qemu-hmi.log` (`vtee` can't open its shared memory here), loads
   the touch agent (step 9) and adds JDWP (not with `qemu.jdwp=0`). The
   `vw_hmi` image isn't changed.
4. **JDWP vs. the class archive.** Azul's JVM refuses an agent while its
   compressed shared class archive is on ("Tool agent requires sharing to be
   disabled"), and the touch agent is one too, so the class preloading
   options always come out of `runHMI.sh` here. On a car they stay unless
   carapp-sdk's `native-boot.sh` adds JDWP.
5. **systemd.** `vw-hmi` is `Type=notify` with a 1 min watchdog and the
   default 150 s start timeout. Both stay on: the HMI reports ready about
   7.5 s after the JVM starts (`START_HMI_WATCHDOG`) and then sends a
   heartbeat every 30 s (`WatchdogSPIImpl`, LGE's `libWatchdogSPINative.so`).
6. **Network.** The kernel gives `eth0` 192.168.0.7, but the car's network
   setup removes it later, and the firewall drops unknown ports both ways.
   `qemu-hostlink.service` keeps the address and opens 22 and 8000.
7. **Skin.** The HMI's initial language/skin change waits for the language
   list from the `language` RSI service, which another ECU provides on the
   car. Without it the skin stays `{none}`, `STARTUP_SKIN_READY` never comes
   and nothing is drawn. LGE's `rsi-mockup` serves RSI services from their
   specs plus `/lge/app_ro/sai/mockup/<name>/`, for the ones listed in
   `/lge/app_ro/sai/mockup/services` (all commented out). Its QEMU drop-in
   bind-mounts that list with `usr/lib/qemu/rsi-mockup.list` added, and
   vw-hmi pulls it in. The list now has every service with a spec except
   those other guest processes serve (see its header). `viwics`
   (carservice_app) serves hvac, lighting, window and a few more with empty
   resources, so it's masked and rsi-mockup serves them instead. Elements
   come from the ICAS3 Car-App SDK's emulator fixtures (`mockup/fixtures/`,
   turned into rsi-mockup files by `tools/gen-mockup.py` in
   `build/overlay/`); the HMI wants references as `{id, name, uri}`
   objects, not the fixtures' URI strings, or climate stays a spinner.
   `backendjobs` stays out: its spec makes rsi-mockup throw and exit.
   `displaycontrol` gets a hand-written element without `activeRGBColor`:
   the HMI uses that as its accent colour (and keeps it across boots), and
   the spec's example value turns the blue to a dark magenta.
8. **Power state.** With a skin, the main area (`ScreenAreaStage`) still
   showed `HMI_USER_PERCEIVED_OFF`, the "car is off" screen: the power state
   comes from the `vehicledynamics` RSI service (resource `powermanagement`,
   field `powerstates`) and stayed `POWER_STATE_NOT_SET`. `rsi-mockup` serves
   it too, from predefined elements in
   `overlay/lge/app_ro/sai/mockup/vehicledynamics/`: power state `on`, and
   ignition and key contact `ON` in `vehicleStates`. Its other resources are
   empty lists, so the mockup doesn't generate doors, theft protection or
   power events from the spec.
   **Clock.** The clock comes from the `Time` RSI service (`times`,
   `CustomerTime`), which rsi-mockup serves too. The guest has no RTC, so
   `run.sh` passes the host's time and UTC offset (`qemu.epoch=`, `qemu.tz=`),
   `hmi-prework.sh` sets the system clock from them, and `qemu-clock.sh`
   (`qemu-clock.service`) posts the time to rsi-mockup each minute.
9. **Touch.** The HMI takes no input from Weston. Touch comes from the RSI
   service `input` (resource `touchPanelStates`), which `touch-app` serves
   from the touch panel it reads over `lge-kipc` from the MCU, so nothing
   comes in here, and the resource is read-only (POST gives 403).
   `userspace/hmi-touch` is a Java agent (`tools/build-hmi-touch.sh`, loaded
   with `-javaagent` by `hmi-prework.sh`) that reads QEMU's USB tablet from
   evdev, scales it to 1560x700 and calls the InputManager's touch handler
   with an `InputPointList`, as `RsiTouchHoverInputDeviceImpl` does. Left
   button down/move/up is a one-finger start/move/end.

Startup also waits 15 s for each missing DSI/RSI service in turn (radio,
media, phone, `displaycontrol`, ...), which is logged as "not registered
within 15000 ms".

## Not done
- Services still missing (radio tuner, media, phone, navigation, ...): their
  tiles and apps show placeholders.
- Multi-touch, and hardware keys (home, volume): only the tablet's left
  button is mapped.
- Speed under TCG.

## Files
- `tools/fetch-mesa.sh` → `build/overlay/usr/lib/qemu/hmi-gl/`
- `overlay/usr/lib/qemu/hmi-prework.sh`, `overlay/etc/systemd/system/vw-hmi.service.d/qemu.conf`
- `overlay/usr/lib/qemu/hostlink.sh`, `overlay/etc/systemd/system/qemu-hostlink.service`
- `overlay/etc/systemd/system/*.service.d/qemu-noreboot.conf`: no reboot when
  those units fail (with `auto_reboot`)
- `overlay/usr/lib/qemu/rsi-mockup-prework.sh`, `overlay/usr/lib/qemu/rsi-mockup.list`,
  `overlay/etc/systemd/system/rsi-mockup.service.d/qemu.conf`,
  `overlay/lge/app_ro/sai/mockup/{vehicledynamics,displaycontrol}/`, `mockup/fixtures/` +
  `tools/gen-mockup.py` → `build/overlay/lge/app_ro/sai/mockup/`, `scripts/masked-units.txt` (viwics)
- `overlay/usr/lib/qemu/qemu-clock.sh`, `overlay/etc/systemd/system/qemu-clock.service`
- `scripts/run.sh`: `QEMU_SERIAL`, `JDWP_PORT`, the JDWP port forward, `qemu.epoch=`/`qemu.tz=`
- `userspace/hmi-touch/`, `tools/build-hmi-touch.sh` → `build/overlay/usr/lib/qemu/hmi-touch.jar`
- `tools/jdi/`: thread and field dumps over JDWP
