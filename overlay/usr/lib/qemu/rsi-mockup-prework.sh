#!/bin/sh
# QEMU: rsi-mockup.service's ExecStartPre (see rsi-mockup.service.d/qemu.conf).
#
# Some RSI services the HMI needs come from other ECUs on the car: without
# "language" it never picks a skin and draws nothing, and without
# "vehicledynamics" (power state) it shows its "off" screen. rsi-mockup.list
# says which are served and why. LGE's rsi-mockup can serve
# RSI services from their specs (/lge/app_ro/sai/spec) plus predefined data in
# /lge/app_ro/sai/mockup/<name>/, for the services listed in
# /lge/app_ro/sai/mockup/services, where every line is commented out. This
# bind-mounts a copy of that list with the services in rsi-mockup.list added.
S=/lge/app_ro/sai/mockup/services
T=/run/qemu-mockup-services
grep -qs " $S " /proc/mounts && exit 0
cp "$S" "$T" || exit 0
grep -v '^#' /usr/lib/qemu/rsi-mockup.list | grep . >> "$T"
A="$(chsmack "$S" | sed -n 's/.*access="\([^"]*\)".*/\1/p')"
[ -n "$A" ] && chsmack -a "$A" "$T"
mount --bind "$T" "$S"
exit 0
