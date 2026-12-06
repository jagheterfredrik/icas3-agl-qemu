#!/bin/sh
# QEMU: vw-hmi's ExecStartPre (see vw-hmi.service.d/qemu.conf).
#
# The HMI gets software GL from /usr/lib/qemu/hmi-gl (tools/fetch-mesa.sh), in
# place of Qualcomm's Adreno libraries. Setting LD_LIBRARY_PATH on the unit
# doesn't reach it: hmiroot.sh and runHMI.sh have SMACK exec labels, the label
# change at exec makes the process secure-exec, and glibc drops LD_* there.
# java has the same label as runHMI.sh, so what runHMI.sh exports does reach
# it. So, for this boot only, a copy of runHMI.sh that
#   - puts the Mesa directory first in its LD_LIBRARY_PATH, and
#   - writes its output to /run/qemu-hmi.log (hmiroot.sh pipes it to vtee,
#     which can't open its shared memory here), and
#   - starts the JVM with a JDWP agent on port 8000 (run.sh forwards it to
#     127.0.0.1:8000 on the host, qemu-hostlink.service opens the guest side),
#     for debuggers and carapp-sdk's nhmi.py push, unless the kernel command
#     line has qemu.jdwp=0: then carapp-sdk's native-boot.sh adds it the way
#     it does on a car, on loopback, and hostlink.sh forwards to that, and
#   - loads hmi-touch.jar (tools/build-hmi-touch.sh) as a Java agent, which
#     turns QEMU's USB tablet into the HMI's touch input.
#     Azul's JVM won't load an agent while its shared class archive is in use
#     ("Tool agent requires sharing to be disabled"), so the class preloading
#     options go.
# is bind-mounted over the original. The vw_hmi image isn't changed.
#
# The guest has no RTC, so before the JVM starts the clock is set from
# run.sh's qemu.epoch= (the host's time at boot) plus the uptime.
E="$(sed -n 's/.*qemu\.epoch=\([0-9]*\).*/\1/p' /proc/cmdline)"
if [ -n "$E" ] && [ "$(date +%Y)" -lt 2020 ]; then
  date -u -s "@$((E + $(cut -d. -f1 /proc/uptime)))" >/dev/null
fi
S=/vw/hmi/runHMI.sh
T=/run/qemu-runHMI.sh
LOG=/run/qemu-hmi.log
GL=/usr/lib/qemu/hmi-gl
JDWP=8000
grep -q 'qemu.jdwp=0' /proc/cmdline && JDWP=
TOUCH=/usr/lib/qemu/hmi-touch.jar
[ -f "$TOUCH" ] || TOUCH=

# /vw is mounted by LGE's early_init, which can lose the race against this
# unit under emulation.
i=0
while [ ! -x /vw/prework_hmi.sh ] && [ $i -lt 150 ]; do sleep 0.2; i=$((i+1)); done

if [ -d "$GL" ] && [ -f "$S" ] && ! grep -qs " $S " /proc/mounts; then
  awk -v gl="$GL" -v out="$LOG" -v jdwp="$JDWP" -v touch="$TOUCH" '
    NR == 1 { print; print "exec >>" out " 2>&1"; next }
    /^[[:space:]]*VMOPTIONS=.*(CompressedShared|Xpreload|SharedLookupCache|PrecompilePreloaded|PrecompiledMethods|LookupCacheFile|PreloadClassListFile)/ { next }
    /^\$JVM \$VMOPTIONS / {
      if (jdwp != "") print "VMOPTIONS=\"-Xdebug -Xnoagent -Xrunjdwp:transport=dt_socket,server=y,suspend=n,address=" jdwp " $VMOPTIONS\""
      if (touch != "") print "VMOPTIONS=\"-javaagent:" touch " $VMOPTIONS\""
    }
    { print }
    /^export LD_LIBRARY_PATH=/ {
      print "export LD_LIBRARY_PATH=" gl ":$LD_LIBRARY_PATH LIBGL_DRIVERS_PATH=" gl "/dri EGL_PLATFORM=wayland GALLIUM_DRIVER=llvmpipe"
    }' "$S" > "$T"
  chmod 755 "$T"
  # The copy needs the original's labels: prework_hmi.sh relabels the whole
  # HMI when runHMI.sh's label looks wrong, and java runs with it.
  A="$(chsmack "$S" | sed -n 's/.*access="\([^"]*\)".*/\1/p')"
  X="$(chsmack "$S" | sed -n 's/.*execute="\([^"]*\)".*/\1/p')"
  [ -n "$A" ] && chsmack -a "$A" "$T"
  [ -n "$X" ] && chsmack -e "$X" "$T"
  : > "$LOG"
  [ -n "$A" ] && chsmack -a "$A" "$LOG"
  if grep -q "^export LD_LIBRARY_PATH=$GL:" "$T"; then
    mount --bind "$T" "$S" && echo "qemu: software GL for the HMI; log in $LOG"
  else
    echo "qemu: no LD_LIBRARY_PATH line in $S; HMI left stock"
  fi
fi

exec /vw/prework_hmi.sh
