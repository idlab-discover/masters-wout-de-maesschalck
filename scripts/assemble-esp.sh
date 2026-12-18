#!/bin/bash
# assemble-esp.sh: developer/deployer role. Writes the vendor UKI and the developer's add-ons onto the EFI system
# partition image (esp-verity.img). The ESP is not protected: everything loaded from it is measured (PCR 4, PCR 12).
# Warns about add-ons that set root= or roothash=; the PCR 12 policy must reject those.
# Usage: assemble-esp.sh   (rebuilt when missing, when the UKI or an add-on is newer, or FORCE=1)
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
