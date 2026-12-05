#!/usr/bin/env bash
# mobiscribe-wave-root — guided root for the MobiScribe WAVE (Allwinner A133, Android 12).
#
# Subcommands:
#   check         verify adb/fastboot tools and that the connected device is a WAVE
#   prep          download + md5-verify the OTA zip and extract stock slot images
#   flash [IMG]   Magisk-patch first (see README step 4), then:
#                 flash IMG (default: newest magisk_patched-*.img in ./) to the
#                 ACTIVE boot slot and verify root after reboot
#   restore IMG   flash a stock boot image to a chosen slot (undo root)
#
# See README.md for the full method, safety notes and troubleshooting.
set -euo pipefail

OTA_DIR="${OTA_DIR:-https://ota.mobiscribe.com/eNote/mobiscribe_andr12_E70P24_user}"
WORKDIR="${WORKDIR:-wave-root-work}"
STOCK_DIR="$WORKDIR/stock"

die() { echo "ERROR: $*" >&2; exit 1; }
info() { echo "==> $*"; }

need() { command -v "$1" >/dev/null 2>&1 || die "missing tool: $1 (see README prerequisites)"; }

adb_one() {
    local n
    n=$(adb devices | awk 'NR>1 && $2=="device" {c++} END {print c+0}')
    [ "$n" -eq 1 ] || die "expected exactly one adb device, found $n (authorize USB debugging on the device?)"
}

wait_fastboot() {
    info "waiting for fastboot device..."
    local i=0
    while [ $i -lt 60 ]; do
        if [ -n "$(fastboot devices)" ]; then return 0; fi
        sleep 2; i=$((i+1))
    done
    die "fastboot device never appeared (check udev rule for 1f3a:1007, replug USB)"
}

cmd_check() {
    need adb; need fastboot; need curl; need unzip; need md5sum
    command -v payload-dumper-go >/dev/null 2>&1 \
        || echo "WARN: payload-dumper-go not in PATH (https://github.com/ssut/payload-dumper-go) — needed for 'prep'"
    adb_one
    local platform device slot
    platform=$(adb shell getprop ro.board.platform | tr -d '\r')
    device=$(adb shell getprop ro.product.device | tr -d '\r')
    slot=$(adb shell getprop ro.boot.slot_suffix | tr -d '\r')
    info "ro.board.platform = $platform   ro.product.device = $device   active slot = $slot"
    case "$platform" in epic) ;; *) echo "WARN: unexpected platform '$platform' — WAVE should report 'epic' (sun50iw10p1)";; esac
    case "$device" in E70P24*) ;; *) echo "WARN: unexpected device '$device' — OTA URL below assumes E70P24";; esac
    info "device looks like a WAVE. OTA dir: $OTA_DIR"
}

cmd_prep() {
    need curl; need unzip; need md5sum
    command -v payload-dumper-go >/dev/null 2>&1 || die "payload-dumper-go not in PATH"
    mkdir -p "$WORKDIR" && cd "$WORKDIR"
    info "downloading md5.sum + update.zip from $OTA_DIR (about 700 MB)"
    curl -fsS -O "$OTA_DIR/md5.sum"
    [ -f update.zip ] || curl -fL -C - -o update.zip "$OTA_DIR/update.zip"
    info "verifying md5"
    md5sum -c md5.sum || die "update.zip failed md5 verification — delete it and retry"
    info "extracting payload.bin"
    unzip -o update.zip payload.bin
    info "extracting stock slot images to $STOCK_DIR — KEEP THESE, they are your restore set"
    mkdir -p stock
    payload-dumper-go -p boot -p vbmeta -p dtbo -p vendor_boot \
        -p vbmeta_system -p vbmeta_vendor -o stock payload.bin
    ls -la stock/
    echo
    info "next: Magisk-patch (README step 4) — you can feed Magisk the URL"
    info "  $OTA_DIR/update.zip"
    info "(https only; the URL field takes OTA zips, not raw .img), or push stock/boot.img"
    info "and use 'Patch firmware / image'. Result lands in /sdcard/Download/magisk_patched-*.img"
}

cmd_flash() {
    need adb; need fastboot
    local img="${1:-}"
    if [ -z "$img" ]; then
        img=$(ls -t magisk_patched-*.img 2>/dev/null | head -1) || true
        [ -n "$img" ] || img=$(ls -t "$WORKDIR"/magisk_patched-*.img 2>/dev/null | head -1) || true
        [ -n "$img" ] || die "no magisk_patched-*.img found — pass the path as argument (after Magisk-patching, see README step 4)"
    fi
    [ -f "$img" ] || die "image not found: $img"
    head -c 8 "$img" | grep -q 'ANDROID!' || die "$img does not start with the ANDROID! boot magic — refusing to flash"

    adb_one
    local slot part
    slot=$(adb shell getprop ro.boot.slot_suffix | tr -d '\r')
    case "$slot" in _a|_b) ;; *) die "could not read active slot (got '$slot')";; esac
    part="boot$slot"
    info "active slot is '$slot' → will flash $part with $img"
    read -r -p "Type 'flash' to write $part: " ok
    [ "$ok" = "flash" ] || die "aborted"

    adb reboot bootloader
    wait_fastboot
    info "flashing $part (note: vendor fastboot getvar lies about slot partitions — ignore 'not supported' noise)"
    fastboot flash "$part" "$img"
    fastboot reboot
    info "waiting for device to boot..."
    sleep 20
    adb wait-for-device
    info "verifying root with 'adb shell su -c id' (accept the prompt on the device if shown)"
    adb shell su -c id
    info "done — expected uid=0(root) context=u:r:magisk:s0"
}

cmd_restore() {
    need adb; need fastboot
    local img="${1:-}"
    [ -n "$img" ] || img="$STOCK_DIR/boot.img"
    [ -f "$img" ] || die "stock boot image not found: $img (run 'prep' first or pass a path)"
    adb_one
    local slot
    slot=$(adb shell getprop ro.boot.slot_suffix | tr -d '\r')
    case "$slot" in _a|_b) ;; *) die "could not read active slot (got '$slot')";; esac
    info "active slot is '$slot'. This restores stock boot to boot$slot (un-roots the device)."
    read -r -p "Type 'restore' to continue: " ok
    [ "$ok" = "restore" ] || die "aborted"
    adb reboot bootloader
    wait_fastboot
    fastboot flash "boot$slot" "$img"
    fastboot reboot
    info "restored stock boot to boot$slot"
}

case "${1:-}" in
    check)  cmd_check ;;
    prep)   cmd_prep ;;
    flash)  shift; cmd_flash "$@" ;;
    restore) shift; cmd_restore "$@" ;;
    *) sed -n '2,12p' "$0"; exit 1 ;;
esac
