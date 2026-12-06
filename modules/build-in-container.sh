#!/bin/bash
# Runs inside the agl-kbuild container. /work = the repository, /cache = agl-kbuild-cache volume
set -euo pipefail
VER=4.4.162
SRC=/cache/linux-$VER

if [[ ! -e $SRC/.prepared ]]; then
  if [[ ! -d $SRC ]]; then
    echo "Fetching linux-$VER"
    curl -fsSL https://cdn.kernel.org/pub/linux/kernel/v4.x/linux-$VER.tar.xz | tar -xJ -C /cache
  fi
  cp /work/kernel/kernel-$VER.config $SRC/.config
  # The vendor config references Qualcomm/LGE symbols vanilla doesn't have;
  # olddefconfig drops them. Everything generic (SMP, PREEMPT, MODULE_UNLOAD) stays.
  make -C $SRC olddefconfig >/dev/null
  make -C $SRC HOSTCFLAGS=-fcommon modules_prepare
  touch $SRC/.prepared
fi

# Vendor ABI fixups: the LGE/Qualcomm msm-4.4 tree changes structs that our
# modules touch. Verified against the 1751 kernel's own code (fb_open, fb_read,
# framebuffer_alloc): struct fb_info has `struct file *file` after `mode`, so
# fbops is at 0x2b8 and sizeof is 792 instead of 784.
if ! grep -q "msm: current file node" $SRC/include/linux/fb.h; then
  sed -i 's|^\(\tstruct fb_videomode \*mode;.*\)$|\1\n\tstruct file *file;\t\t/* msm: current file node */|' $SRC/include/linux/fb.h
  grep -q "msm: current file node" $SRC/include/linux/fb.h || { echo "fb.h fixup failed"; exit 1; }
fi

# Everything built here lands in build/overlay/, which patch-rootfs.sh copies
# into the rootfs image.
OUT=/work/build/overlay
rm -rf $OUT && mkdir -p $OUT/usr/lib/qemu/weston

for m in /work/modules/*/; do
  [[ -f $m/Makefile ]] || continue
  make -C $SRC M=$m modules
  cp $m/*.ko $OUT/usr/lib/qemu/
  make -C $SRC M=$m clean >/dev/null
done
for ko in $OUT/usr/lib/qemu/*.ko; do
  echo "$(basename $ko): $(modinfo -F vermagic $ko)"
done

# Userspace: no-libc stub libgbm for Weston (see userspace/gbm-stub)
gcc -O2 -fPIC -shared -nostdlib -Wl,-soname,libgbm.so \
  -o $OUT/usr/lib/qemu/weston/libgbm.so /work/userspace/gbm-stub/gbm_stub.c
echo "libgbm.so stub built"
