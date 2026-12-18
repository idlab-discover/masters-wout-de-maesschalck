#!/bin/bash
# =============================================================================
# launch-vm-nosvsm.sh -- E27 BASELINE ONLY: the same guest as launch-vm.sh, as a plain
# SEV-SNP guest WITHOUT COCONUT-SVSM (so: no vTPM, no measured boot, guest at VMPL0).
#
# What is the same as launch-vm.sh: the QEMU binary, -cpu, memory backend and size, vCPUs,
# the SNP policy (0x30000, which the IGVM file sets for the SVSM launch), the three disks,
# virtio, slirp, the debug port and the serial console. And the firmware: OVMF_FD must be the
# OVMF.fd that was packed into coconut-qemu.igvm, so the only difference is the SVSM layer.
# What differs: -bios OVMF_FD instead of igvm-cfg, no device-plane=2 (one plane: the guest runs
# at VMPL0), and the ESP (esp-nosvsm.img = esp-verity.img + an add-on with systemd.tpm2_wait=0,
# make-nosvsm-esp.sh; without it the guest waits for a TPM that does not exist).
#
# This launch cannot be attested by our chain: there is no vTPM, the agent is skipped and the
# KBS never releases the key. It exists only to measure what the SVSM costs at boot.
#
# Usage:   OVMF_FD=/path/to/OVMF.fd launch-vm-nosvsm.sh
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
    # shellcheck disable=SC2054  # commas are part of QEMU's option syntax
    net=(-netdev "user,id=net0"
         -device virtio-net-pci,netdev=net0,iommu_platform=on,romfile=)
fi

log "Launching the SAME guest as plain SEV-SNP, WITHOUT the SVSM (E27 baseline)"
echo "Firmware: $OVMF_FD ($(sha256sum "$OVMF_FD" | cut -c1-16)…)"
echo "Disks: vda = $(basename "$ESP_IMG"), vdb = $(basename "$ROOTFS_IMG") (read-only), vdc = extensions"
echo "Exit QEMU: Ctrl-A then x."
sleep 2

sudo env LD_LIBRARY_PATH="$IGVM_LIBDIR" "$QEMU" \
    -enable-kvm \
    -cpu EPYC-v4 \
    -machine q35,confidential-guest-support=sev0,memory-backend=ram1,kernel-irqchip=split \
    -object memory-backend-memfd,id=ram1,size="$MEM",share=true,prealloc=false,reserve=false \
    -object sev-snp-guest,id=sev0,cbitpos=51,reduced-phys-bits=1,policy=0x30000 \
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
    -debugcon file:"$WORKDIR/ovmf-debug-nosvsm.log" -global isa-debugcon.iobase=0x402 \
    -nographic -serial mon:stdio
