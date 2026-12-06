#!/usr/bin/env bash
# Software OpenGL ES for the HMI under QEMU.
#
# The HMI's GL binding (libjopengl_es3.so) links Qualcomm's libEGL_adreno.so and
# libGLESv2_adreno.so, whose GSL layer kills the process when it can't reach the
# Adreno GPU over HAB. This puts Mesa (llvmpipe) from Ubuntu 16.04 arm64 in
# their place, in a directory only the HMI's search path sees:
#   build/overlay/usr/lib/qemu/hmi-gl/       Mesa + the libraries the guest lacks
#   build/overlay/usr/lib/qemu/hmi-gl/dri/   swrast_dri.so (llvmpipe)
# Ubuntu 16.04 has the guest's glibc (2.23). vw-hmi.service.d/qemu.conf sets
# LD_LIBRARY_PATH and LIBGL_DRIVERS_PATH for the HMI.
#
# Usage: tools/fetch-mesa.sh   (downloads ~33 MB into build/mesa/, cached)
set -euo pipefail
source "$(dirname "$0")/../scripts/config.sh"

MIRROR=http://ports.ubuntu.com/ubuntu-ports
CACHE="$BUILD_DIR/mesa"
OUT="$BUILD_DIR/overlay/usr/lib/qemu/hmi-gl"
# Mesa and everything it links that the guest doesn't have (or has in a build
# Mesa can't use, like Qualcomm's libdrm). glibc, libstdc++, zlib, expat,
# libffi, libtinfo and wayland come from the guest.
PKGS=(libegl1-mesa libgles2-mesa libgl1-mesa-dri libwayland-egl1-mesa libgbm1 libglapi-mesa libllvm6.0
      libxcb1 libxcb-dri2-0 libxcb-dri3-0 libxcb-present0 libxcb-xfixes0 libxcb-sync1 libx11-xcb1
      libxshmfence1 libx11-6 libxau6 libxdmcp6 libbsd0 libedit2 libsensors4 libelf1
      libdrm2 libdrm-nouveau2 libdrm-radeon1 libdrm-amdgpu1 libdrm-freedreno1)

mkdir -p "$CACHE/debs"
for pocket in xenial xenial-updates; do
  [[ -s "$CACHE/Packages-$pocket.xz" ]] ||
    curl -sfo "$CACHE/Packages-$pocket.xz" "$MIRROR/dists/$pocket/main/binary-arm64/Packages.xz"
done

# Package -> pool path, newest pocket wins
python3 - "$CACHE" "${PKGS[@]}" > "$CACHE/files.txt" <<'EOF'
import lzma, sys
cache, want = sys.argv[1], sys.argv[2:]
idx = {}
for pocket in ("xenial", "xenial-updates"):
    for stanza in lzma.open("%s/Packages-%s.xz" % (cache, pocket)).read().decode().split("\n\n"):
        d = dict(l.split(": ", 1) for l in stanza.splitlines() if ": " in l and not l.startswith(" "))
        if "Package" in d:
            idx[d["Package"]] = d["Filename"]
missing = [p for p in want if p not in idx]
if missing:
    sys.exit("not in the index: " + " ".join(missing))
print("\n".join(idx[p] for p in want))
EOF

ROOT="$(mktemp -d)"
trap 'rm -rf "$ROOT"' EXIT
while read -r f; do
  deb="$CACHE/debs/$(basename "$f")"
  [[ -s "$deb" ]] || curl -sfo "$deb" "$MIRROR/$f"
  x="$(mktemp -d)"
  (cd "$x" && ar x "$deb" && tar xf data.tar.* -C "$ROOT")
  rm -rf "$x"
done < "$CACHE/files.txt"

L="$ROOT/usr/lib/aarch64-linux-gnu"
rm -rf "$OUT"
mkdir -p "$OUT/dri"
# patch-rootfs.sh copies regular files only, so every name is a real copy.
cp -L "$L/mesa-egl/libEGL.so.1" "$OUT/libEGL.so.1"
cp -L "$L/mesa-egl/libEGL.so.1" "$OUT/libEGL_adreno.so"
cp -L "$L/mesa-egl/libGLESv2.so.2" "$OUT/libGLESv2.so.2"
cp -L "$L/mesa-egl/libGLESv2.so.2" "$OUT/libGLESv2_adreno.so"
# Qualcomm's libwaylandegl.so.1 is their wl_egl_window; Mesa's EGL needs its own.
cp -L "$L/libwayland-egl.so.1" "$OUT/libwayland-egl.so.1"
cp -L "$L/libwayland-egl.so.1" "$OUT/libwaylandegl.so.1"
for so in libglapi.so.0 libgbm.so.1 libLLVM-6.0.so.1 libxcb.so.1 libxcb-dri2.so.0 libxcb-dri3.so.0 \
          libxcb-present.so.0 libxcb-xfixes.so.0 libxcb-sync.so.1 libX11-xcb.so.1 libxshmfence.so.1 \
          libX11.so.6 libXau.so.6 libXdmcp.so.6 libedit.so.2 libsensors.so.4 libelf.so.1 \
          libdrm.so.2 libdrm_nouveau.so.2 libdrm_radeon.so.1 libdrm_amdgpu.so.1 libdrm_freedreno.so.1; do
  cp -L "$L/$so" "$OUT/$so"
done
cp -L "$ROOT/lib/aarch64-linux-gnu/libbsd.so.0" "$OUT/libbsd.so.0"
cp -L "$L/dri/swrast_dri.so" "$OUT/dri/swrast_dri.so"
# libEGL links Mir for a platform we never use. Its symbols are bound lazily,
# so any library under that name satisfies the loader.
cp -L "$L/libXau.so.6" "$OUT/libmirclient.so.9"

# The HMI preloads LGE's image loader, which links Qualcomm's libgbm.so through
# libNmeSDK -> libOmxCore; that one brings up GSL and kills the process too.
# Weston's stub (build-guest.sh, userspace/gbm-stub) stands in. Mesa's own GBM
# is libgbm.so.1, a different name.
STUB="$BUILD_DIR/overlay/usr/lib/qemu/weston/libgbm.so"
[[ -f "$STUB" ]] || { echo "missing $STUB - run scripts/build-guest.sh"; exit 1; }
cp "$STUB" "$OUT/libgbm.so"

echo "Mesa for the HMI in $OUT ($(du -sh "$OUT" | cut -f1))"
