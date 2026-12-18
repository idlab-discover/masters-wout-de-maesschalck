#!/bin/bash
# make-nosvsm-esp.sh -- E27: the boot disk for the no-SVSM baseline.
#
# A COPY of esp-verity.img (the vendor UKI + the developer add-on, byte-identical) plus one more
# add-on, zz-tpm2wait0.addon.efi, whose command line is "systemd.tpm2_wait=0". systemd-stub loads
# add-ons in file-name order, so it comes after the UKI's "systemd.tpm2_wait=1" and the
# tpm2-generator takes the last value (to be confirmed on the probe boot: no ~90 s wait in the
# initrd). Without a TPM, tpm2_wait=1 would make tpm2.target wait for a device that never comes.
# The attested ESP (esp-verity.img) is not touched; nothing measured changes.
#
# Usage:   make-nosvsm-esp.sh          (writes esp-nosvsm.img next to this script)
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SVSM_TEST="${SVSM_TEST:-$(dirname "$HERE")}"
# shellcheck source=/dev/null
. "$SVSM_TEST/common.sh"
check_tools ukify guestfish

SRC="$ESP_IMG"                                   # esp-verity.img (common.sh)
OUT="${NOSVSM_ESP:-$HERE/esp-nosvsm.img}"
ADDON="$HERE/zz-tpm2wait0.addon.efi"
[[ -f "$SRC" ]] || die "no $SRC (assemble-esp.sh)"

ukify build --cmdline="systemd.tpm2_wait=0" --output="$ADDON.tmp"
mv "$ADDON.tmp" "$ADDON"
cp --sparse=always "$SRC" "$OUT.tmp"
fs=$(sudo guestfish --ro -a "$OUT.tmp" run : list-filesystems | awk -F': ' '$2 == "vfat" {print $1; exit}')
[[ -n "$fs" ]] || die "no FAT file system found in $SRC"
sudo guestfish -a "$OUT.tmp" -m "$fs" <<EOF
copy-in $ADDON /EFI/BOOT/BOOTX64.EFI.extra.d/
EOF
echo "Add-ons on $(basename "$OUT"):"
sudo guestfish --ro -a "$OUT.tmp" -m "$fs" ls /EFI/BOOT/BOOTX64.EFI.extra.d/
mv "$OUT.tmp" "$OUT"
echo "Wrote $OUT (from $(basename "$SRC"), $(stat -c %y "$SRC" | cut -c1-19))"
