#!/bin/bash
# =============================================================================
# launch-vm.sh -- ROLE: PLATFORM OPERATOR.
#
# Boots the three disks it is handed as a SEV-SNP guest on COCONUT-SVSM
# (SVSM + vTPM at VMPL0, OVMF at VMPL2). It builds nothing and trusts nothing
# it boots: whatever is on the disks shows up in the attestation evidence.
#
#   INPUTS    esp-verity.img     boot disk with the UKI (+ add-ons)   vda
#             rootfs.img         read-only verity root (or base-os.img in rw mode)   vdb
#             extensions.img     developer sysext disk                vdc
#             the SVSM stack: QEMU (svsm-v7.1 branch), IGVM, libigvm
#
# The matched "7.1 set" (kernel, QEMU, SVSM) must stay as it is until
# 2026-12-31. Defaults assume the host layout (QEMU in ~/bin, IGVM from
# svsm-v71/ next to the scripts); other machines: scripts/local.env.
#
# Run it in tmux: QEMU dies with its terminal, and the vTPM (a new EK every
# boot) dies with QEMU. Exit QEMU with Ctrl-A then x.
#
# Usage:   launch-vm.sh
# Settings: QEMU IGVM IGVM_LIBDIR MEM SMP ROOTFS_MODE (see common.sh)
#
# No host port is forwarded into the guest (2026-12-04): the SSH forward was a leftover of the old
# script (no SSH login works in this image) and made QEMU exit when its port was taken (2026-11-21).
# =============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
. "$SCRIPT_DIR/common.sh"

# SVSM stack (matched 7.1 generation; see svsm/setup-log.md)
QEMU="${QEMU:-$HOME/bin/qemu-svsm-v71/bin/qemu-system-x86_64}"
IGVM="${IGVM:-$SVSM_TEST/svsm-v71/bin/coconut-qemu.igvm}"
IGVM_LIBDIR="${IGVM_LIBDIR:-$HOME/igvminst/lib/x86_64-linux-gnu}"
MEM="${MEM:-4G}"
SMP="${SMP:-4}"

stage_launch() {
    log "Launching the SEV-SNP guest on COCONUT-SVSM ($ROOTFS_MODE root)"
    [[ -x "$QEMU" ]] || die "QEMU not found: $QEMU"
    [[ -f "$IGVM" ]] || die "IGVM not found: $IGVM"
    # The root disk: the verity GPT disk, attached read-only (the guest can't
    # write to it anyway; readonly=on makes QEMU refuse too), or base-os.img.
    local root_img root_opts
    if [[ "$ROOTFS_MODE" == verity ]]; then
        root_img="$ROOTFS_IMG"; root_opts=",readonly=on"
    else
        root_img="$BASE_OS_IMG"; root_opts=""
    fi
    local f
    for f in "$root_img" "$ESP_IMG" "$EXTENSIONS_IMG"; do
        [[ -f "$f" ]] || die "missing $f (vendor: build-image.sh; developer: build-sysext.sh, assemble-esp.sh)"
    done

    # Sanity check: kernel and QEMU must agree on KVM_CAP_PLANES (249 = 7.1 line)
    local hdr
    hdr="/usr/src/linux-headers-$(uname -r)/include/uapi/linux/kvm.h"
    if [[ -f "$hdr" ]]; then
        echo "Host KVM_CAP_PLANES: $(awk '/define KVM_CAP_PLANES /{print $3}' "$hdr")  (QEMU svsm-v7.1 expects 249)"
    fi

    # Networking only if this QEMU was built with slirp
    local net=()
    if LD_LIBRARY_PATH="$IGVM_LIBDIR" "$QEMU" -netdev help 2>/dev/null | grep -qw user; then
        # shellcheck disable=SC2054  # commas are part of QEMU's option syntax
        net=(-netdev "user,id=net0"
             -device virtio-net-pci,netdev=net0,iommu_platform=on,romfile=)
        echo "Network: user-mode (slirp), outbound only: no host port is forwarded into the guest (use the serial console)"
    else
        warn "QEMU has no slirp (-netdev user); launching without network. Rebuild qemu-v71 with --enable-slirp."
    fi

    echo
    # The ESP with our UKI comes first and has bootindex=0. The cloud
    # image has its own ESP (shim + grub + fbx64); if OVMF boots that one,
    # fbx64 writes a boot entry and cold-resets, and -no-reboot then exits.
    if [[ "$ROOTFS_MODE" == verity ]]; then
        echo "Disks: vda = $(basename "$ESP_IMG") (UKI, boots first), vdb = $(basename "$root_img") (read-only verity root, found by roothash), vdc = extensions"
        echo "Root hash: $(cat "$ROOTFS_ROOTHASH" 2>/dev/null || echo '?')"
    else
        echo "Disks: vda = $(basename "$ESP_IMG") (UKI, boots first), vdb = base-os (root, by LABEL), vdc = extensions"
    fi
    echo "In the guest:"
    echo "  (automatic at boot: keylime-push-agent, svsm-evidence, svsm-sysext)"
    echo "  systemctl status keylime-push-agent svsm-evidence svsm-sysext --no-pager ; hello-ext"
    echo "  systemctl status systemd-pcrphase-initrd systemd-pcrmachine --no-pager"
    echo "  tpm2_pcrread sha256:0,1,2,3,4,5,6,7,11,15 ; snpguest --version"
    if [[ "$ROOTFS_MODE" == verity ]]; then
        echo "  findmnt / /sysroot ; dmsetup table root ; veritysetup status root ; cat /proc/cmdline"
    fi
    echo "Exit QEMU: Ctrl-A then x.   SVSM/OVMF debug output also goes to $WORKDIR/ovmf-debug.log"
    sleep 2

    sudo env LD_LIBRARY_PATH="$IGVM_LIBDIR" "$QEMU" \
        -enable-kvm \
        -cpu EPYC-v4 \
        -machine q35,confidential-guest-support=sev0,memory-backend=ram1,igvm-cfg=igvm0,kernel-irqchip=split,device-plane=2 \
        -object memory-backend-memfd,id=ram1,size="$MEM",share=true,prealloc=false,reserve=false \
        -object sev-snp-guest,id=sev0,cbitpos=51,reduced-phys-bits=1 \
        -object igvm-cfg,id=igvm0,file="$IGVM" \
        -smp "$SMP" \
        -no-reboot \
        -vga none \
        -drive file="$ESP_IMG",if=none,id=esp,format=raw \
        -device virtio-blk-pci,drive=esp,bootindex=0 \
        -drive file="$root_img",if=none,id=root,format=raw"$root_opts" \
        -device virtio-blk-pci,drive=root \
        -drive file="$EXTENSIONS_IMG",if=none,id=ext,format=raw \
        -device virtio-blk-pci,drive=ext \
        "${net[@]}" \
        -debugcon file:"$WORKDIR/ovmf-debug.log" -global isa-debugcon.iobase=0x402 \
        -nographic -serial mon:stdio
}

enter_workdir
stage_launch
