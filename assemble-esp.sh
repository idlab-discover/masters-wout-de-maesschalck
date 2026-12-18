#!/bin/bash
# =============================================================================
# assemble-esp.sh -- ROLE: DEVELOPER / DEPLOYER (the party that combines the
# vendor's UKI with its own UKI add-ons). Not the platform operator: the
# operator is the untrusted host in our threat model and only boots the disk
# it is handed.
#
# The ESP (EFI System Partition) is the small FAT32 disk the firmware reads
# first. This script writes
#     \EFI\BOOT\BOOTX64.EFI                 the vendor's UKI, unchanged
#     \EFI\BOOT\BOOTX64.EFI.extra.d\*.addon.efi   the developer's UKI add-ons
# into a GPT disk image. Nothing on the ESP is protected: what the firmware
# loads from it is hashed into PCR 4 (UKI and every add-on), and an add-on's
# command line into PCR 12, so a swapped file changes the PCRs and fails
# attestation.
#
#   INPUTS    the vendor's UKI (uki-verity.efi; build-image.sh)
#             optional add-ons: ADDON_DIR/*.addon.efi (default WORKDIR/addons/)
#   OUTPUT    esp-verity.img (esp.img in ROOTFS_MODE=rw)
#
# The ESP is rebuilt when it is missing, when the UKI or an add-on is newer
# than it, or with FORCE=1. To drop an add-on again: remove it from ADDON_DIR
# and delete the ESP image.
#
# Add-on guard: an add-on whose command line sets root= or roothash= could try
# to change which root filesystem boots. Whether systemd-stub ignores such
# settings in add-ons is NOT verified here, so the script only warns; the
# verifier's policy for PCR 12 must reject such a value.
#
# Usage:   assemble-esp.sh
# =============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
. "$SCRIPT_DIR/common.sh"

ADDON_DIR="${ADDON_DIR:-$WORKDIR/addons}"

check_addon() {
    local a="$1" cmd
    if cmd=$(python3 "$SCRIPT_DIR/pe_tools.py" section "$a" .cmdline 2>/dev/null) && [[ -n "$cmd" ]]; then
        echo "  $(basename "$a"): cmdline: $cmd"
        if grep -qE '(^| )(root|roothash|usrhash)=' <<<"$cmd"; then
            warn "$(basename "$a") sets root=/roothash=/usrhash=: it may try to change the root filesystem; the PCR 12 policy must reject this value"
        fi
    else
        echo "  $(basename "$a"): no .cmdline section"
    fi
}

stage_esp() {
    log "EFI system partition: vendor UKI + developer add-ons"
    [[ -f "$UKI_EFI" ]] || die "no $UKI_EFI; run $SCRIPT_DIR/build-image.sh first"

    local addons=() a
    if [[ -d "$ADDON_DIR" ]]; then
        while IFS= read -r -d '' a; do addons+=("$a"); done \
            < <(find "$ADDON_DIR" -maxdepth 1 -name '*.addon.efi' -print0 | sort -z)
    fi
    echo "UKI:     $(basename "$UKI_EFI")"
    if ((${#addons[@]})); then
        echo "Add-ons (from $ADDON_DIR):"
        for a in "${addons[@]}"; do check_addon "$a"; done
    else
        echo "Add-ons: none (put *.addon.efi in $ADDON_DIR)"
    fi

    local rebuild=0
    if need "$ESP_IMG" || [[ "$UKI_EFI" -nt "$ESP_IMG" ]]; then rebuild=1; fi
    for a in "${addons[@]}"; do [[ "$a" -nt "$ESP_IMG" ]] && rebuild=1; done

    if ((rebuild)); then
        dd if=/dev/zero of="$ESP_IMG" bs=1M count=128 status=none
        parted -s "$ESP_IMG" mklabel gpt mkpart ESP fat32 1MiB 100% set 1 esp on
        LOOP_DEV=$(sudo losetup -Pf --show "$ESP_IMG")
        sudo mkfs.fat -F32 "${LOOP_DEV}p1" >/dev/null
        mkdir -p "$WORKDIR/mnt_esp"
        sudo mount "${LOOP_DEV}p1" "$WORKDIR/mnt_esp"
        sudo mkdir -p "$WORKDIR/mnt_esp/EFI/BOOT"
        sudo cp "$UKI_EFI" "$WORKDIR/mnt_esp/EFI/BOOT/BOOTX64.EFI"
        if ((${#addons[@]})); then
            sudo mkdir -p "$WORKDIR/mnt_esp/EFI/BOOT/BOOTX64.EFI.extra.d"
            for a in "${addons[@]}"; do
                sudo cp "$a" "$WORKDIR/mnt_esp/EFI/BOOT/BOOTX64.EFI.extra.d/"
            done
        fi
        sudo umount "$WORKDIR/mnt_esp"
        rmdir "$WORKDIR/mnt_esp"
        sudo losetup -d "$LOOP_DEV"; LOOP_DEV=""
        echo "Wrote $(basename "$ESP_IMG")"
    else
        echo "Using existing $(basename "$ESP_IMG") (nothing newer; FORCE=1 or delete it to rebuild)"
    fi
}

enter_workdir
check_tools parted mkfs.fat losetup python3
stage_esp
echo
echo "Next: $SCRIPT_DIR/launch-vm.sh"
