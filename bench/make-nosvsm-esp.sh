#!/bin/bash
# make-nosvsm-esp.sh: E28, boot disk for the baselines: a copy of esp-verity.img plus an add-on with
# systemd.tpm2_wait=0 (loaded last), so a guest without TPM does not wait for one. The attested ESP is untouched.
# Usage: make-nosvsm-esp.sh   (NOSVSM_ESP= sets the output; regenerate after every vendor rebuild)
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SVSM_TEST="${SVSM_TEST:-$(dirname "$HERE")}"
# shellcheck source=/dev/null
. "$SVSM_TEST/scripts/common.sh"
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
