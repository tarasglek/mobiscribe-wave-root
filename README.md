# mobiscribe-wave-root

Root guide for the **MobiScribe WAVE** e-ink device (Netronix E70P24 hardware, Allwinner A133).

Verified end-to-end on a stock, locked device — no bootloader unlock required, no exploit
needed. The entire method relies on two vendor quirks:

1. **The OTA server is a public directory index.** The full, signed OTA package
   (including the factory `boot.img` inside its A/B payload) can be downloaded from
   any computer.
2. **The vendor u-boot fastboot accepts `fastboot flash` without any unlock check.**
   `ro.boot.flash.locked=1` and `sys.oem_unlock_allowed=0` are reported by Android,
   but the bootloader's fastboot implementation never consults them.

Root is achieved by Magisk-patching the stock `boot.img` and flashing it back with the
same fastboot. The device is **not** unlocked, `vbmeta` stays stock, and verified boot
state is untouched (u-boot on this device does not enforce boot image hashes in practice —
a Magisk-patched boot boots fine).

> **Warning:** flashing boot images always carries a brick risk. Read the
> [Safety & fallback](#safety--fallback) section before you start. You alone are
> responsible for your device.

## Device facts (verified on hardware)

| Property | Value |
|---|---|
| Model | MobiScribe WAVE (Netronix E70P24) |
| SoC | Allwinner A133 (sun50iw10p1, platform `epic`, board `exdroid`), 4× Cortex-A53 |
| Android | 12 (SPL 2022-02-05) |
| Kernel | 5.4.161 |
| Slots | A/B (virtual A/B): `boot_a`/`boot_b`, `dtbo_*`, `vbmeta_*`, `vendor_boot_*`, no dedicated `recovery` partition |
| Bootloader | Locked (`ro.boot.flash.locked=1`), OEM unlocking not allowed (`sys.oem_unlock_allowed=0`) |
| Boot partition size | 64 MiB (`0x4000000`) |
| Buttons | **Power only** — no volume keys, so no button-combo FEL/recovery entry |
| USB IDs | Bootloader/fastboot: `1f3a:1010` (Allwinner) |

## Prerequisites

- Linux host with `adb` and `fastboot` (android platform-tools)
- `unzip`, `curl`, `md5sum`
- [payload-dumper-go](https://github.com/ssut/payload-dumper-go) (Go port of the
  ChromeOS payload dumper; prebuilt binaries on its releases page) or the Python
  `update_payload` tooling
- The [Magisk](https://github.com/topjohnwu/Magisk) APK (v31.1 was used and verified;
  current releases should work equally)
- USB debugging enabled on the device (Settings → About → tap build number 7×,
  Developer options → USB debugging), and the RSA prompt accepted

Optional but recommended: a udev rule so fastboot can see the Allwinner bootloader
device without root:

```udev
# /etc/udev/rules.d/51-allwinner-fastboot.rules
SUBSYSTEM=="usb", ATTR{idVendor}=="1f3a", ATTR{idProduct}=="1010", MODE="0666", GROUP="plugdev"
```

## Method overview

```
vendor OTA server ──► update.zip ──► payload.bin ──► boot.img (stock)
                                                        │
                                          Magisk app "patch" flow
                                                        ▼
                                        magisk_patched-XXXXX.img
                                                        │
                            fastboot flash boot_<active slot>   (no unlock check)
                                                        ▼
                                                 Magisk root
```

## Step-by-step

### 0. Identify your device's OTA directory

The updater app reads its base URL from `/system/etc/ota.conf` on the device:

```
adb shell cat /system/etc/ota.conf
# → https://ota.mobiscribe.com/eNote/mobiscribe_andr12
```

The device-specific directory is `<base>_<variant>_user` where `<variant>` comes from
`ro.product.device` (`E70P24_android` → `E70P24`):

```
adb shell getprop ro.product.device     # E70P24_android
```

So for the B&W WAVE the OTA directory is:

```
https://ota.mobiscribe.com/eNote/mobiscribe_andr12_E70P24_user/
```

It is a plain Apache index containing:

- `update.zip` (~700 MB) — the full OTA package with an A/B `payload.bin`
- `version.ntx` — current firmware version string
- `change_log.ntx` — human-readable changelog
- `md5.sum` — md5 of `update.zip`

Confirm your own path by fetching the directory index in a browser or with `curl`.
(If your unit reports a different `ro.product.device`, adjust accordingly; a color
variant would append `_CFA`.)

### 1. Download and verify the OTA package

```bash
mkdir -p wave-root && cd wave-root
OTA_DIR=https://ota.mobiscribe.com/eNote/mobiscribe_andr12_E70P24_user

curl -O "$OTA_DIR/md5.sum"
curl -C - -O "$OTA_DIR/update.zip"        # ~700 MB, resumable

md5sum -c md5.sum                          # must say OK
```

### 2. Extract the stock boot image

`update.zip` contains `payload.bin` (the A/B update payload). Extract it, then use
`payload-dumper-go` to pull out the images you may need:

```bash
unzip update.zip payload.bin

# list what's inside
payload-dumper-go -l payload.bin

# extract boot plus the other boot-chain images (useful as restore stock)
payload-dumper-go -p boot -p vbmeta -p dtbo -p vendor_boot \
  -p vbmeta_system -p vbmeta_vendor -o stock payload.bin

ls -la stock/
# boot.img is 67108864 bytes (64 MiB)
```

**Keep the `stock/` directory safe.** It is your factory restore set.

Note: you cannot dump the boot partition from a running device instead — the
shell user is denied block-device access, and SELinux is enforcing.

### 3. Install Magisk on the device

```bash
adb install Magisk-v31.1.apk     # from https://github.com/topjohnwu/Magisk/releases
```

### 4. Patch with Magisk

Two ways to feed the boot image to Magisk — both produce
`/sdcard/Download/magisk_patched-*.img`:

**Option A — URL flow (verified end-to-end, and the only one that avoids file-picker
taps):** push `stock/boot.img` to the device, open Magisk → **Install** →
**Patch firmware / image**. In the *Enter image URL* field, paste the vendor's
**https** URL of the OTA zip, e.g.

```
https://ota.mobiscribe.com/eNote/mobiscribe_andr12_E70P24_user/update.zip
```

then OK. Magisk downloads the zip, extracts `boot` from the payload itself, and
patches it.

Gotchas discovered the hard way:

- **The URL field only accepts OTA zips / payloads, not raw `.img` files.**
- **`http://` is rejected** — the Magisk app targets a modern API level and blocks
  cleartext traffic. Use the vendor's own `https` URL (no self-signed local server
  tricks needed — the vendor OTA is already https).

**Option B — classic file flow:** push `stock/boot.img` to the device
(`adb push stock/boot.img /sdcard/Download/`), open Magisk → **Install** →
**Patch firmware / image**, and pick the file in the system file picker.

Both are easy to drive over adb if you'd rather script the taps:
`uiautomator dump` + `input tap <x> <y>` works on the e-ink screen (e-ink refresh is
slow — sleep generously between taps, and retry a tap if it seems dropped).

Pull the result:

```bash
adb pull /sdcard/Download/magisk_patched-XXXXX.img .
```

Sanity-check it: it must start with the `ANDROID!` boot image magic and be roughly the
size of the stock image (~64 MiB).

### 5. Flash the patched boot to the ACTIVE slot

Determine the currently active slot **before** rebooting:

```bash
adb shell getprop ro.boot.slot_suffix
# → _a  or  _b
```

You flash the boot partition of that same slot:

```bash
adb reboot bootloader
fastboot devices                      # should list the Allwinner fastboot

# if slot is _b:
fastboot flash boot_b magisk_patched-XXXXX.img
# (if slot is _a, flash boot_a instead)

fastboot reboot
```

Notes about this fastboot (all verified empirically):

- **No unlock check.** `fastboot flash boot_b` just writes — the "locked" state is
  decorative in this Allwinner BSP fastboot.
- **`fastboot getvar` lies.** It answers `(boot_b) not supported` / `FAILED` style
  noise for slot partitions and misreports sizes, but the actual flash resolves the
  partition by GPT name and succeeds. Don't let the getvar output scare you; do let
  the flash command's final `OKAY` reassure you.
- Don't flash the *inactive* slot's boot: the inactive slot is your fallback.

### 6. Verify root

After boot:

```bash
adb shell su -c id
# uid=0(root) ... context=u:r:magisk:s0
```

Root survives reboots (verified over power-cycles); the Magisk daemon lives in
`/data/adb/magisk`. Grant the shell superuser once via the Magisk app prompt if
`su` from adb doesn't answer.

## Safety & fallback

- **A/B slots are your safety net.** You flash only the active slot's `boot`. The
  other slot still holds its factory boot image; if the patched boot fails to boot,
  u-boot's slot retry logic exhausts and falls back to the untouched slot, and the
  device boots stock Android. Fix the bad slot from there.
- **Keep the extracted `stock/` images on the host.** A full un-root is a single
  command, using the same unlock-free fastboot:

  ```bash
  adb reboot bootloader
  fastboot flash boot_b stock/boot.img    # whichever slot you patched
  fastboot reboot
  ```

  `restore.sh` in this repo wraps this.
- **Bootloader itself is never touched.** This method writes only `boot_<slot>`.
  No SPL/u-boot/vbmeta writes, so the classic "hard brick" scenarios don't apply.
- **Advanced escape hatch** (not needed in the verified run): this fastboot also
  accepts a `misc` partition write. Flashing a bootloader-message image whose
  command is `bootonce-bootloader` makes the next boot drop straight into fastboot —
  a deterministic recovery path if Android won't start and you need fastboot access
  (note the "bootonce" command clears after firing).
- Charge the device before starting. There are no button combos to reach fastboot
  without Android (power-only device), so everything hinges on adb and the fallback
  slot behaving.

## OTA updates and root

- The OTA updater writes the **inactive** slot and flips slots. After applying an
  OTA you boot the new stock boot image → **root is lost** (device is fine).
- Re-applying takes ~15 minutes: download the new `update.zip` from the OTA
  directory, extract its `boot.img`, Magisk-patch it, flash to the new active slot.
  The method doesn't depend on the firmware version — it depends on the vendor's
  bootloader behavior, which OTAs rarely change.
- Alternatively, right after an OTA is staged (before the reboot), use Magisk's
  **"Install to inactive slot"** so the freshly written slot gets a patched boot
  in one go.
- Nothing else is wiped: `/data` (and Magisk's databases) survive OTAs untouched.

## Troubleshooting

| Symptom | Fix |
|---|---|
| Magisk URL download fails instantly | You used `http://`. Cleartext is blocked; use the vendor's `https` URL. |
| Magisk URL field rejects your `.img` | The field takes OTA zips/payloads only. Use the file-pick flow for raw images, or point it at `update.zip`. |
| `fastboot` sees no device | Check the udev rule (VID `1f3a`, PID `1010`); replug after `adb reboot bootloader`. |
| `fastboot getvar partition-size:boot_b` says "not supported" | Known firmware quirk — getvar output for slot partitions is unreliable. The flash itself works. |
| Device won't boot after flash | Let it retry; u-boot falls back to the other slot. Once booted (or via the `misc`/`bootonce-bootloader` escape hatch), `fastboot flash boot_<slot> stock/boot.img` to restore. |
| Taps ignored when driving the UI via `input tap` | E-ink refresh lag. `sleep` between taps, re-`uiautomator dump` to re-locate buttons, retry taps. |
| Need Wi-Fi from adb | `adb shell cmd wifi connect-network <ssid> wpa2 <password>` (passphrase is the 4th argument). |
| Want to dump boot from Android instead | You can't — shell is denied block-device access and SELinux is enforcing. Use the OTA payload. |
| `su` from adb hangs | Accept the superuser prompt on the device (or grant `shell` in Magisk's Superuser tab). |

## Why no FEL?

Allwinner's FEL (BootROM) mode is the classic last-resort on this SoC family, but the
WAVE has **no volume buttons** — the power-only design makes button-combo FEL entry
impossible, and adb is required to reach the bootloader anyway. FEL tooling
(`sunxi-fel`) also cannot read eMMC without a helper U-Boot. The fastboot path here
makes all of that unnecessary.

## Files in this repo

- `root.sh` — guided host-side helper: verifies the device, downloads + verifies the
  OTA, extracts stock images, and flashes/verifies with slot checks.
- `restore.sh` — one-command restore of a stock boot image to a slot.

## Credits

- [Magisk](https://github.com/topjohnwu/Magisk) by topjohnwu — the patching/rooting
  framework.
- [payload-dumper-go](https://github.com/ssut/payload-dumper-go) by ssut — fast
  A/B OTA payload extraction.
- The MobiScribe/Netronix OTA server being a plain open index — this guide would not
  exist without it.
- Method verified on real hardware; findings shared in the hope that it helps other
  WAVE owners. No vendor code or firmware images are included here.

## License

MIT — see [LICENSE](LICENSE).
