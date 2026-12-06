#!/usr/bin/env bash
# Build the guest-side pieces in a Linux container:
#   - out-of-tree kernel modules (modules/*/) for the AGL 4.4.162 kernel
#   - userspace helpers (userspace/gbm-stub)
# Output goes to build/overlay/; scripts/patch-rootfs.sh installs it into the
# rootfs image afterwards.
#
# Container runtime: CONTAINER=container|docker|podman, default the first one
# found (Apple's `container` CLI on macOS, then docker, then podman). The
# modules are built natively for aarch64, so on an x86 host the runtime needs
# arm64 emulation (Docker Desktop has it; podman/docker on Linux need
# qemu-user-static / binfmt).
set -euo pipefail
source "$(dirname "$0")/config.sh"

running() {  # is this runtime installed and its service up?
  command -v "$1" >/dev/null || return 1
  case "$1" in
    container) container system status 2>/dev/null | grep -Eq '^status +running' ;;
    *) "$1" info >/dev/null 2>&1 ;;
  esac
}
if [[ -z "${CONTAINER:-}" ]]; then
  for c in container docker podman; do running "$c" && { CONTAINER=$c; break; }; done
fi
if [[ -z "${CONTAINER:-}" ]] || ! running "$CONTAINER"; then
  echo "No running container runtime. Start one of:"
  echo "  container system start      (Apple container, macOS 26)"
  echo "  Docker Desktop / dockerd    (docker)"
  echo "  podman machine start        (podman on macOS)"
  exit 1
fi
echo "Building with $CONTAINER"
PLATFORM=()
[[ "$CONTAINER" != container ]] && PLATFORM=(--platform linux/arm64)

# Kernel tree lives in a named volume: host-shared mounts can't hold its symlinks
mkdir -p "$BUILD_DIR"
"$CONTAINER" volume inspect agl-kbuild-cache >/dev/null 2>&1 || "$CONTAINER" volume create agl-kbuild-cache >/dev/null
# Layer-cached. stdin must be closed or `container build` can block on the tty.
"$CONTAINER" build ${PLATFORM[@]+"${PLATFORM[@]}"} -t agl-kbuild "$REPO_DIR/modules" </dev/null >"$BUILD_DIR/kbuild-image.log" 2>&1 \
  || { tail -20 "$BUILD_DIR/kbuild-image.log"; exit 1; }
"$CONTAINER" run --rm ${PLATFORM[@]+"${PLATFORM[@]}"} \
  -v "$REPO_DIR:/work" \
  -v agl-kbuild-cache:/cache \
  agl-kbuild bash /work/modules/build-in-container.sh </dev/null

want="4.4.162 SMP preempt mod_unload aarch64"
for ko in "$BUILD_DIR"/overlay/usr/lib/qemu/*.ko; do
  grep -aqF "vermagic=$want" "$ko" || { echo "vermagic mismatch in $ko"; exit 1; }
done
echo "Built into $BUILD_DIR/overlay (module vermagic: $want)"
