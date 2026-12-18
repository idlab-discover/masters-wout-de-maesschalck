#!/bin/bash
# =============================================================================
# build-sysext.sh -- ROLE: DEVELOPER.
#
# Builds the developer's payload: a systemd-sysext (squashfs + dm-verity) with
# the developer's software, on its own small disk (extensions.img).
#
#   provision   fetch .debs, build snpguest, assemble sysext-root/ (needs
#               network + the Keylime agent build): provision-sysext.sh
#   pack        sysext-root/ -> myext.raw + hash tree + extensions.img
#   all         both (default)
#
#   INPUTS    sysext-root/ (from provision), the vendor's Ubuntu version
#             (UBUNTU_VERSION_ID: the extension-release file must match the
#             guest's os-release or systemd-sysext refuses the extension)
#   OUTPUTS   myext.raw, myext.verity, myext.roothash, extensions.img (a LUKS2 container
#             around an ext4 with those three files + the MANIFEST), keyserve/test-luks.key
#
# 'pack' rebuilds only when sysext-root/usr/lib/svsm-sysext/MANIFEST is newer
# than myext.raw (or FORCE=1). A sysext-only change never touches the vendor's
# outputs, so PCR 0/4/11 stay the same.
#
# Note: the sysext's verity salt is random, so its root hash changes with every
# rebuild; the extensions disk is not measured (yet): the developer's UKI
# add-on is meant to pin this root hash.
#
# Encryption (LUKS2) gives the sysext confidentiality, NOT integrity (XTS is malleable): integrity
# comes from the dm-verity tree INSIDE the container, whose root hash the add-on pins. The key is a
# local test key (see common.sh); the ext4 inside has NO label, so that /dev/disk/by-label/svsm-ext
# names only the container. An extensions.img that is not LUKS is rebuilt.
#
# Usage:   build-sysext.sh [provision|pack|all]
# =============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
. "$SCRIPT_DIR/common.sh"

MODE="${1:-all}"

stage_sysext() {
    log "systemd-sysext payload + dm-verity"
    local manifest="$SYSEXT_ROOT/usr/lib/svsm-sysext/MANIFEST"
    [[ -f "$manifest" ]] || die "no $manifest; run '$0 provision' first"
    if need "$WORKDIR/$EXT_NAME.raw" || need "$EXTENSIONS_IMG" \
       || [[ "$manifest" -nt "$WORKDIR/$EXT_NAME.raw" ]] \
       || ! cryptsetup isLuks "$EXTENSIONS_IMG" 2>/dev/null; then
        # Must match the guest's os-release, or systemd-sysext refuses it
        grep -q "VERSION_ID=\"$UBUNTU_VERSION_ID\"" \
            "$SYSEXT_ROOT/usr/lib/extension-release.d/extension-release.$EXT_NAME" \
            || die "extension-release.$EXT_NAME does not say VERSION_ID=\"$UBUNTU_VERSION_ID\""

        mksquashfs "$SYSEXT_ROOT" "$WORKDIR/$EXT_NAME.raw" -noappend -quiet -all-root
        veritysetup format "$WORKDIR/$EXT_NAME.raw" "$WORKDIR/$EXT_NAME.verity" > "$WORKDIR/verity_info.txt"
        awk '/Root hash:/ {print $3}' "$WORKDIR/verity_info.txt" | tr -d '\n' > "$WORKDIR/$EXT_NAME.roothash"
        echo "sysext: $(du -h "$WORKDIR/$EXT_NAME.raw" | cut -f1), root hash $(cat "$WORKDIR/$EXT_NAME.roothash")"
        echo "Contents: $(ls "$SYSEXT_ROOT/usr/bin" | tr '\n' ' ')"

        # extensions disk: LUKS2 container around an ext4 with sysext + verity + roothash + MANIFEST.
        # The test key is created once and reused (a new key would not open older disks).
        mkdir -p "$KEYSERVE_DIR"
        if [[ ! -s "$LUKS_KEY" ]]; then
            ( umask 077; head -c 64 /dev/urandom > "$LUKS_KEY" )
            echo "New LUKS test key: $LUKS_KEY (serve this folder to the guest, see runbook)"
        fi
        local mb
        # + 64: the LUKS2 header takes 16 MiB, ext4 metadata and slack the rest
        mb=$(( ( $(stat -c %s "$WORKDIR/$EXT_NAME.raw") + $(stat -c %s "$WORKDIR/$EXT_NAME.verity") ) / 1048576 + 64 ))
        dd if=/dev/zero of="$EXTENSIONS_IMG" bs=1M count="$mb" status=none
        # --label svsm-ext: the vendor image's svsm-sysext.service finds the CONTAINER by it.
        # pbkdf2/1000: the key is 64 random bytes, so a slow KDF adds nothing (argon2id would want
        # up to 1 GiB of RAM in a small guest).
        sudo cryptsetup luksFormat --batch-mode --type luks2 --cipher aes-xts-plain64 --key-size 512 \
            --pbkdf pbkdf2 --pbkdf-force-iterations 1000 --label svsm-ext \
            --key-file "$LUKS_KEY" "$EXTENSIONS_IMG"
        sudo cryptsetup open --key-file "$LUKS_KEY" "$EXTENSIONS_IMG" "$LUKS_MAP"
        sudo mkfs.ext4 -q -F "/dev/mapper/$LUKS_MAP"      # no -L: see the header
        mkdir -p "$WORKDIR/mnt_ext"
        sudo mount "/dev/mapper/$LUKS_MAP" "$WORKDIR/mnt_ext"
        sudo cp "$WORKDIR/$EXT_NAME.raw" "$WORKDIR/$EXT_NAME.verity" "$WORKDIR/$EXT_NAME.roothash" "$WORKDIR/mnt_ext/"
        sudo cp "$manifest" "$WORKDIR/mnt_ext/$EXT_NAME.MANIFEST"
        sudo umount "$WORKDIR/mnt_ext"
        rmdir "$WORKDIR/mnt_ext"
        sudo cryptsetup close "$LUKS_MAP"
    else
        echo "Using existing $(basename "$EXTENSIONS_IMG") (root hash $(cat "$WORKDIR/$EXT_NAME.roothash" 2>/dev/null || echo '?'))"
    fi
}

enter_workdir
case "$MODE" in
    provision)
        "$SCRIPT_DIR/provision-sysext.sh"
        ;;
    pack)
        check_tools mksquashfs veritysetup mkfs.ext4 cryptsetup
        stage_sysext
        ;;
    all)
        check_tools mksquashfs veritysetup mkfs.ext4 cryptsetup
        "$SCRIPT_DIR/provision-sysext.sh"
        stage_sysext
        ;;
    *)
        die "usage: $0 [provision|pack|all]"
        ;;
esac
echo
echo "Developer outputs in $WORKDIR: $(basename "$EXTENSIONS_IMG") ($EXT_NAME.roothash)"
echo "Next: $SCRIPT_DIR/assemble-esp.sh, then $SCRIPT_DIR/launch-vm.sh"
