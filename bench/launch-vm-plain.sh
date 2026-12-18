#!/bin/bash
# =============================================================================
# launch-vm-plain.sh -- E27 BASELINE ONLY: the same guest as launch-vm.sh, as an ORDINARY KVM VM:
# no SEV-SNP (no memory encryption, no launch measurement), no SVSM, no vTPM.
#
# What is the same as launch-vm.sh: the QEMU binary, -cpu, memory backend and size, vCPUs,
# the SNP policy (0x30000, which the IGVM file sets for the SVSM launch), the three disks,
# virtio, slirp, the debug port and the serial console. And the firmware: OVMF_FD must be the
# OVMF.fd that was packed into coconut-qemu.igvm, so the only difference is the SVSM layer.
# What differs from launch-vm-nosvsm.sh: no confidential-guest-support and no sev-snp-guest object;
# the rest (OVMF_FD, the ESP esp-nosvsm.img with systemd.tpm2_wait=0, disks, memory) is the same,
# so normal VM vs cVM vs cVM + SVSM differ only in the confidential-computing layers.
#
# This launch cannot be attested by our chain: there is no vTPM, the agent is skipped and the
# KBS never releases the key. It exists only to measure what the SVSM costs at boot.
#
# Usage:   OVMF_FD=/path/to/OVMF.fd launch-vm-plain.sh
# Settings: OVMF_FD (required), NOSVSM_ESP, QEMU, IGVM_LIBDIR, MEM, SMP (as launch-vm.sh; no host port
#           forwarded into the guest since 2026-12-04)
# =============================================================================
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SVSM_TEST="${SVSM_TEST:-$(dirname "$HERE")}"
# shellcheck source=/dev/null
. "$SVSM_TEST/common.sh"

QEMU="${QEMU:-$HOME/bin/qemu-svsm-v71/bin/qemu-system-x86_64}"
IGVM_LIBDIR="${IGVM_LIBDIR:-$HOME/igvminst/lib/x86_64-linux-gnu}"
MEM="${MEM:-4G}"
SMP="${SMP:-4}"
OVMF_FD="${OVMF_FD:-}"
ESP_IMG="${NOSVSM_ESP:-$HERE/esp-nosvsm.img}"

[[ "$ROOTFS_MODE" == verity ]] || die "only the verity root is supported here"
[[ -x "$QEMU" ]] || die "QEMU not found: $QEMU"
[[ -n "$OVMF_FD" && -f "$OVMF_FD" ]] || die "set OVMF_FD to the OVMF.fd inside coconut-qemu.igvm (got '$OVMF_FD')"
for f in "$ROOTFS_IMG" "$ESP_IMG" "$EXTENSIONS_IMG"; do
    [[ -f "$f" ]] || die "missing $f (the no-SVSM ESP: $HERE/make-nosvsm-esp.sh)"
done

net=()
if LD_LIBRARY_PATH="$IGVM_LIBDIR" "$QEMU" -netdev help 2>/dev/null | grep -qw user; then
    # No iommu_platform=on here (2026-11-21: QEMU refused it, "VIRTIO_F_IOMMU_PLATFORM was supported by
    # neither legacy nor transitional device"). The flag tells the guest to send device DMA through the
    # DMA API (bounce buffers in shared memory), which a CVM needs and an ordinary VM does not use.
    # shellcheck disable=SC2054  # commas are part of QEMU's option syntax
    net=(-netdev "user,id=net0"
         -device virtio-net-pci,netdev=net0,romfile=)
fi

log "Launching the SAME guest as an ordinary KVM VM (no SEV-SNP, no SVSM; E27 baseline)"
echo "Firmware: $OVMF_FD ($(sha256sum "$OVMF_FD" | cut -c1-16)…)"
echo "Disks: vda = $(basename "$ESP_IMG"), vdb = $(basename "$ROOTFS_IMG") (read-only), vdc = extensions"
echo "Exit QEMU: Ctrl-A then x."
sleep 2

sudo env LD_LIBRARY_PATH="$IGVM_LIBDIR" "$QEMU" \
    -enable-kvm \
    -cpu EPYC-v4 \
    -machine q35,memory-backend=ram1,kernel-irqchip=split \
    -object memory-backend-memfd,id=ram1,size="$MEM",share=true,prealloc=false,reserve=false \
    -bios "$OVMF_FD" \
    -smp "$SMP" \
    -no-reboot \
    -vga none \
    -drive file="$ESP_IMG",if=none,id=esp,format=raw \
    -device virtio-blk-pci,drive=esp,bootindex=0 \
    -drive file="$ROOTFS_IMG",if=none,id=root,format=raw,readonly=on \
    -device virtio-blk-pci,drive=root \
    -drive file="$EXTENSIONS_IMG",if=none,id=ext,format=raw \
    -device virtio-blk-pci,drive=ext \
    "${net[@]}" \
    -debugcon file:"$WORKDIR/ovmf-debug-plain.log" -global isa-debugcon.iobase=0x402 \
    -nographic -serial mon:stdio
