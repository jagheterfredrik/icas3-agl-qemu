#!/usr/bin/env bash
# Build the HMI's QEMU touch agent (userspace/hmi-touch) against the
# firmware's HMI jar, into build/overlay/usr/lib/qemu/hmi-touch.jar.
# hmi-prework.sh adds it to the JVM with -javaagent. Needs a JDK (11+) on the
# host. The jar is read straight out of images/vw_hmi.img (scripts/prepare-images.sh)
# for the build only; nothing of it ends up in the output.
set -euo pipefail
source "$(dirname "$0")/../scripts/config.sh"

command -v javac >/dev/null || { echo "javac missing (install a JDK 11+)"; exit 1; }
IMG="$IMG_DIR/vw_hmi.img"
[[ -f "$IMG" ]] || { echo "missing $IMG - run scripts/prepare-images.sh"; exit 1; }
OUT="$BUILD_DIR/overlay/usr/lib/qemu"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

NAME="$("$DEBUGFS" -R "ls -p /hmi/jar" "$IMG" 2>/dev/null | awk -F/ '$6 ~ /^MIBHMI-STD-.*\.jar$/ { print $6; exit }')"
[[ -n "$NAME" ]] || { echo "no MIBHMI-STD jar under /hmi/jar in $IMG"; exit 1; }
"$DEBUGFS" -R "dump /hmi/jar/$NAME $TMP/hmi.jar" "$IMG" >/dev/null 2>&1

javac --release 8 -Xlint:-options -nowarn -cp "$TMP/hmi.jar" -d "$TMP/classes" "$REPO_DIR"/userspace/hmi-touch/*.java
printf 'Manifest-Version: 1.0\nPremain-Class: qemu.hmitouch.HmiTouch\n' > "$TMP/MANIFEST.MF"
mkdir -p "$OUT"
jar cfm "$OUT/hmi-touch.jar" "$TMP/MANIFEST.MF" -C "$TMP/classes" .
echo "built $OUT/hmi-touch.jar (against $NAME)"
