#!/bin/sh
# QEMU: start Weston on the ramfb fbdev. Shell is chosen on the kernel command
# line (run.sh --ivi / --desktop): qemu.shell=ivi uses the car's weston.ini.
#
# Weston must pick up the stub libgbm in /usr/lib/qemu/weston (the real one
# exits the process when the Adreno GPU is unreachable). /usr/bin/weston has a
# SMACK64EXEC label and file capabilities, so a normal exec runs it in glibc
# secure-execution mode, where LD_LIBRARY_PATH is ignored. Going through the
# dynamic loader directly avoids that.
CONFIG=/etc/xdg/weston/weston-qemu-desktop.ini
grep -q "qemu.shell=ivi" /proc/cmdline && CONFIG=/etc/xdg/weston/weston.ini
exec /lib/ld-linux-aarch64.so.1 --library-path /usr/lib/qemu/weston \
  /usr/bin/weston --idle-time=0 --tty=1 --backend=fbdev-backend.so \
  --device=/dev/fb0 --config="$CONFIG" --log=/run/platform/weston/weston.log
