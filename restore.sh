#!/usr/bin/env bash
# Restore a stock boot image to a chosen slot on the MobiScribe WAVE.
# Usage: ./restore.sh <boot.img> <slot>   e.g. ./restore.sh stock/boot.img _b
#
# The vendor fastboot has no unlock check, so this works exactly like the root
# flash. Safe undo path: A/B fallback boots the other (untouched) slot while you
# do this from a booted system, or see README "Safety & fallback".
set -euo pipefail

[ $# -eq 2 ] || { echo "usage: $0 <stock-boot.img> <_a|_b>" >&2; exit 1; }
img=$1; slot=$2

command -v fastboot >/dev/null || { echo "fastboot not found" >&2; exit 1; }
[ -f "$img" ] || { echo "image not found: $img" >&2; exit 1; }
case "$slot" in _a|_b) ;; *) echo "slot must be _a or _b" >&2; exit 1;; esac
head -c 8 "$img" | grep -q 'ANDROID!' || { echo "$img lacks ANDROID! boot magic" >&2; exit 1; }

echo "==> rebooting to bootloader"
adb reboot bootloader

echo "==> waiting for fastboot"
ok=0
for i in $(seq 1 30); do
    if [ -n "$(fastboot devices)" ]; then ok=1; break; fi
    sleep 2
done
[ "$ok" = 1 ] || { echo "fastboot device never appeared" >&2; exit 1; }

echo "==> flashing stock boot to boot$slot"
fastboot flash "boot$slot" "$img"
fastboot reboot
echo "==> done. The device now boots the stock boot image on slot $slot."
