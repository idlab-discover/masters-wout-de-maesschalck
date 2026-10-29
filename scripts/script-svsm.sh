#!/bin/bash
# =============================================================================
# script-svsm.sh -- build and launch a UKI + dm-verity sysext guest on the
# COCONUT-SVSM (SEV-SNP, VMPL0 SVSM + vTPM, OVMF at VMPL2).
#
# Based on the known-working plain-SNP script (script.sh.bc). Differences:
#   * Guest = Ubuntu 26.04 LTS cloud image (kernel 7.0), because SVSM guests
#     need >= 6.16 and CONFIG_TCG_SVSM. The 24.04 image ships 6.8.
#   * Kernel/initrd for the UKI come from the GUEST image, not the host
#     (the host now runs 7.1.0-svsm+).
#   * Launch uses the matched 7.1 stack: QEMU svsm-v7.1 + IGVM from SVSM
#     f2f612cb^ (see svsm/setup-log.md in the thesis knowledge base).
#   * No network and no apt inside the image build: packages and binaries
#     are provisioned ahead of time by provision-sysext.sh (debs/base is
#     installed offline into the image, sysext-root becomes the sysext).
#   * ROOTFS_MODE=verity (default, layout 5): the root filesystem is a
#     read-only squashfs protected by dm-verity, on one GPT disk whose two
#     partition UUIDs are derived from the verity root hash. The UKI command
#     line carries only roothash=<hex>, so the measured UKI (PCR 4, PCR 11)
#     pins exactly one root filesystem. Writes go to a RAM overlay
#     (systemd.volatile=overlay). ROOTFS_MODE=rw boots the writable
#     base-os.img as before (own uki.efi / esp.img).
#
# Lives in and works from ~/svsm_test on cc-education1:
#   ~/svsm_test/script-svsm.sh        this script
#   ~/svsm_test/provision-sysext.sh   run this first (fetches debs, snpguest)
#   ~/svsm_test/svsm-v71/             SVSM build (IGVM)
#   ~/svsm_test/svsm-guest/           everything this script creates
# It can be started from any directory. Every stage is skipped when its
# output exists; set FORCE=1 to rebuild everything, or delete the file.
#
# Usage:
#   ~/svsm_test/script-svsm.sh            # build what is missing, then launch
#   ~/svsm_test/script-svsm.sh build      # build only
#   ~/svsm_test/script-svsm.sh launch     # launch only (images must exist)
# =============================================================================
set -euo pipefail

# ------------------------------------------------------------------ config ---
# Everything can be overridden from the environment, e.g. MEM=8G ./script-svsm.sh
SVSM_TEST="${SVSM_TEST:-$HOME/svsm_test}"
WORKDIR="${WORKDIR:-$SVSM_TEST/svsm-guest}"

# Guest OS
UBUNTU_RELEASE="${UBUNTU_RELEASE:-resolute}"      # 26.04 LTS
UBUNTU_VERSION_ID="${UBUNTU_VERSION_ID:-26.04}"   # must match the guest's /etc/os-release
CLOUD_IMG_URL="${CLOUD_IMG_URL:-https://cloud-images.ubuntu.com/releases/${UBUNTU_RELEASE}/release/ubuntu-${UBUNTU_VERSION_ID}-server-cloudimg-amd64.img}"
CLOUD_IMG="$WORKDIR/ubuntu-${UBUNTU_VERSION_ID}-cloudimg.qcow2"
BASE_OS_IMG="$WORKDIR/base-os.img"
BASE_OS_SIZE="${BASE_OS_SIZE:-10G}"
ROOT_PASSWORD="${ROOT_PASSWORD:-toor}"
NETCFG="${NETCFG:-$WORKDIR/01-netcfg.yaml}"   # generated if missing
MIN_KERNEL="6.16"

# Provisioned by provision-sysext.sh
DEB_BASE="${DEB_BASE:-$WORKDIR/debs/base}"
SYSEXT_ROOT="${SYSEXT_ROOT:-$WORKDIR/sysext-root}"
EXT_NAME="${EXT_NAME:-myext}"
IMAGE_LAYOUT="6"   # bump when stage 1 changes; older images are refused
                   # 5: initrd also gets dm-verity, overlay, systemd-veritysetup, volatile-root
                   # 6: generic (non-hostonly) initrd: no build-VM disks baked in

# Root filesystem: verity (read-only squashfs + dm-verity, default) or rw (writable base-os.img)
ROOTFS_MODE="${ROOTFS_MODE:-verity}"
ROOTFS_SQFS="$WORKDIR/rootfs.squashfs"        # data: the filesystem itself
ROOTFS_VERITY="$WORKDIR/rootfs.verity"        # hash tree (Merkle tree) over the data
ROOTFS_ROOTHASH="$WORKDIR/rootfs.roothash"    # 32-byte root of that tree, as hex
ROOTFS_IMG="${ROOTFS_IMG:-$WORKDIR/rootfs.img}"   # GPT disk the guest boots from (data + hash partitions)
ROOTFS_COMP="${ROOTFS_COMP:-zstd}"            # squashfs compressor (guest kernel: zlib, xz, zstd built in)
ROOTFS_EPOCH="${ROOTFS_EPOCH:-1767225600}"    # fixed timestamp for every file (2026-01-01 UTC): reproducible squashfs
KEEP_TREE="${KEEP_TREE:-0}"                   # 1 = keep the extracted rootfs-tree/ for inspection
# GPT partition types from the Discoverable Partitions Specification (x86-64)
GPT_TYPE_ROOT="4F68BCE3-E8CD-4DB1-96E7-FBCAF984B709"          # Linux root (x86-64)
GPT_TYPE_ROOT_VERITY="2C7357ED-EBD2-46D9-AEC1-23D437EC2BF5"   # Linux root verity (x86-64)

# UKI. systemd.tpm2_wait=1: make tpm2.target wait for the TPM device, so the
# measured-UKI units (pcrphase etc.) do not run before tpm_svsm has loaded.
# verity mode: stage 5 appends roothash=<hex>; nothing on this line depends on
# the platform (no device names), so one UKI value is valid on any host.
case "$ROOTFS_MODE" in
    verity)
        UKI_CMDLINE="${UKI_CMDLINE:-console=ttyS0 ro root=/dev/mapper/root systemd.volatile=overlay systemd.tpm2_wait=1}"
        UKI_EFI="$WORKDIR/uki-verity.efi"
        ESP_IMG="$WORKDIR/esp-verity.img"
        ;;
    rw)
        UKI_CMDLINE="${UKI_CMDLINE:-console=ttyS0 rw root=LABEL=cloudimg-rootfs systemd.tpm2_wait=1}"
        UKI_EFI="$WORKDIR/uki.efi"
        ESP_IMG="$WORKDIR/esp.img"
        ;;
    *)
        echo "ERROR: ROOTFS_MODE must be verity or rw (got '$ROOTFS_MODE')" >&2; exit 1
        ;;
esac

# SVSM stack (matched 7.1 generation; see svsm/setup-log.md)
QEMU="${QEMU:-$HOME/bin/qemu-svsm-v71/bin/qemu-system-x86_64}"
IGVM="${IGVM:-$SVSM_TEST/svsm-v71/bin/coconut-qemu.igvm}"
IGVM_LIBDIR="${IGVM_LIBDIR:-$HOME/igvminst/lib/x86_64-linux-gnu}"
MEM="${MEM:-4G}"
SMP="${SMP:-4}"
SSH_PORT="${SSH_PORT:-2222}"

FORCE="${FORCE:-0}"
MODE="${1:-all}"

# ----------------------------------------------------------------- helpers ---
log()  { echo -e "\n\033[1;34m==> $*\033[0m"; }
warn() { echo -e "\033[1;33mWARNING: $*\033[0m" >&2; }
die()  { echo -e "\033[1;31mERROR: $*\033[0m" >&2; exit 1; }
need() { [[ "$FORCE" == 1 || ! -e "$1" ]]; }   # true if $1 must be (re)built

version_ge() { [[ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n1)" == "$2" ]]; }

# 32 hex digits -> 8-4-4-4-12 UUID text. systemd-veritysetup-generator copies
# the raw first / last 16 bytes of the root hash and prints them this way
# (veritysetup-generator.c, determine_device), so no UUID version bits.
fmt_uuid() { local h="${1,,}"; echo "${h:0:8}-${h:8:4}-${h:12:4}-${h:16:4}-${h:20:12}"; }

check_tools() {
    local missing=()
    for t in "$@"; do command -v "$t" >/dev/null 2>&1 || missing+=("$t"); done
    ((${#missing[@]} == 0)) || die "missing host tools: ${missing[*]}
  Ubuntu packages: qemu-utils libguestfs-tools squashfs-tools cryptsetup-bin systemd-ukify parted dosfstools fdisk wget"
}

cleanup() {
    # Unmount/detach anything a failed run left behind
    for m in "$WORKDIR/mnt_ext" "$WORKDIR/mnt_esp"; do
        mountpoint -q "$m" 2>/dev/null && sudo umount "$m" || true
        rmdir "$m" 2>/dev/null || true
    done
    if [[ -n "${LOOP_DEV:-}" ]]; then sudo losetup -d "$LOOP_DEV" 2>/dev/null || true; fi
}
trap cleanup EXIT

# ------------------------------------------------------------------ stages ---
stage_base_os() {
    log "[1/7] Guest base image (Ubuntu $UBUNTU_VERSION_ID)"
    if need "$CLOUD_IMG"; then
        echo "Downloading $CLOUD_IMG_URL"
        wget -q --show-progress -O "$CLOUD_IMG.part" "$CLOUD_IMG_URL"
        mv "$CLOUD_IMG.part" "$CLOUD_IMG"
    fi

    if ! need "$BASE_OS_IMG"; then
        # Refuse images from older/failed builds (they lack the marker
        # written as the very last customisation step).
        if ! sudo virt-cat -a "$BASE_OS_IMG" /etc/svsm-guest-built 2>/dev/null | grep -q "^layout=$IMAGE_LAYOUT\$"; then
            die "$BASE_OS_IMG is from an incomplete or older build (no layout=$IMAGE_LAYOUT in /etc/svsm-guest-built).
  Delete it and rerun (the UKI and rootfs are rebuilt from it automatically):  rm '$BASE_OS_IMG'"
        fi
        echo "Using existing $BASE_OS_IMG ($(sudo virt-cat -a "$BASE_OS_IMG" /etc/svsm-guest-built))"
        return
    fi

    # Build into a temp file; it only becomes base-os.img when every
    # mandatory step succeeded, so a failed run is never reused.
    local tmp="$BASE_OS_IMG.tmp"
    rm -f "$tmp"
    qemu-img convert -f qcow2 -O raw "$CLOUD_IMG" "$tmp"
    qemu-img resize -f raw "$tmp" "$BASE_OS_SIZE"

    if [[ ! -f "$NETCFG" ]]; then
        # DHCP on any en* interface, via networkd (same as the baseline)
        cat > "$NETCFG" <<'EOF'
network:
  version: 2
  renderer: networkd
  ethernets:
    default_interface:
      match:
        name: en*
      dhcp4: true
EOF
        echo "Wrote $NETCFG"
    fi

    # Pre-fetched .debs (provision-sysext.sh): installed offline with dpkg.
    ls "$DEB_BASE"/*.deb >/dev/null 2>&1 \
        || die "no .debs in $DEB_BASE; run $SVSM_TEST/provision-sysext.sh first"
    echo "Installing offline into the image: $(cd "$DEB_BASE" && printf '%s ' *.deb)"

    # Everything below runs without network. Order matters: packages before
    # dracut, so the initrd can pick up the TPM2 libraries.
    #  - growpart: cloud-init (which grows the root fs at boot) is removed
    #  - 90-svsm.conf: tpm_svsm + sev-guest drivers in the initrd, plus the
    #    libtss2 libraries systemd dlopens and systemd-tpm2-generator +
    #    tpm2.target, so systemd.tpm2_wait=1 also applies in the initrd
    #    (install_items). Not dracut's
    #    tpm2-tss module: it refuses to install without the tpm2 binary,
    #    which lives in the sysext.
    #  - hostonly="no" (layout 6): Ubuntu's dracut builds host-only initrds,
    #    which record the disks of the machine they are built on (here the
    #    cloud image: root=UUID=... in etc/cmdline.d, and waits for its BOOT
    #    and UEFI partitions). On the verity disk those don't exist, so the
    #    boot hung. A generic initrd only follows the UKI command line, and
    #    its measured value doesn't depend on one VM's disk layout.
    #  - layout 5, for the read-only root: dm-verity + overlay drivers, dracut's
    #    dm + systemd-veritysetup modules (generator + systemd-veritysetup turn
    #    roothash= into /dev/mapper/root), and systemd-volatile-root (puts a
    #    RAM overlay on top for systemd.volatile=overlay). Harmless in rw mode.
    sudo virt-customize -a "$tmp" --no-network \
        --run-command 'growpart /dev/sda 1 && resize2fs /dev/sda1 || true' \
        --root-password "password:$ROOT_PASSWORD" \
        --uninstall cloud-init \
        --copy-in "$NETCFG:/etc/netplan/" \
        --run-command 'chmod 600 /etc/netplan/*.yaml' \
        --mkdir /var/lib/extensions \
        --mkdir /var/tmp/svsm-debs \
        --copy-in "$DEB_BASE:/var/tmp/svsm-debs" \
        --run-command 'dpkg -i /var/tmp/svsm-debs/base/*.deb && rm -rf /var/tmp/svsm-debs' \
        --run-command 'libs="";
                       for l in libtss2-esys.so.0 libtss2-rc.so.0 libtss2-mu.so.0 libtss2-sys.so.1 libtss2-tcti-device.so.0 libtss2-tctildr.so.0; do
                           f=/usr/lib/x86_64-linux-gnu/$l; [ -e "$f" ] && libs="$libs $f";
                       done;
                       for f in /usr/lib/systemd/system-generators/systemd-tpm2-generator /usr/lib/systemd/system/tpm2.target \
                                /usr/lib/systemd/systemd-volatile-root /usr/lib/systemd/system/systemd-volatile-root.service; do
                           [ -e "$f" ] && libs="$libs $f";
                       done;
                       { echo "# SVSM guest: vTPM + SNP guest drivers, the TPM2 libraries systemd dlopens, and systemd-tpm2-generator + tpm2.target (so systemd.tpm2_wait=1 works in the initrd)";
                         echo "# layout 5: read-only dm-verity root (roothash=) with a RAM overlay (systemd.volatile=overlay)";
                         echo "add_drivers+=\" tpm_svsm sev-guest dm-verity overlay \"";
                         echo "add_dracutmodules+=\" dm systemd-veritysetup \"";
                         echo "# layout 6: generic initrd (no host disk UUIDs, no root= in etc/cmdline.d)";
                         echo "hostonly=\"no\"";
                         echo "hostonly_cmdline=\"no\"";
                         echo "install_items+=\"$libs \"";
                       } > /etc/dracut.conf.d/90-svsm.conf' \
        --run-command 'depmod -a "$(ls /lib/modules | sort -V | tail -n1)"' \
        --run-command 'dracut -f --kver "$(ls /lib/modules | sort -V | tail -n1)"' \
        --write "/etc/svsm-guest-built:layout=$IMAGE_LAYOUT
built by script-svsm.sh on $(date -Iseconds)
base debs: $(cd "$DEB_BASE" && printf '%s ' *.deb)
"

    mv "$tmp" "$BASE_OS_IMG"
}

stage_check_kernel() {
    log "[2/7] Checking the guest kernel"
    local kfile
    kfile=$(sudo virt-ls -a "$BASE_OS_IMG" /boot | grep '^vmlinuz-' | sort -V | tail -n1) \
        || die "no vmlinuz-* in the guest's /boot"
    GUEST_KERNEL_VER="${kfile#vmlinuz-}"
    local base="${GUEST_KERNEL_VER%%-*}"     # 7.0.0-34-generic -> 7.0.0
    echo "Guest kernel: $GUEST_KERNEL_VER"
    version_ge "$base" "$MIN_KERNEL" \
        || die "guest kernel $base < $MIN_KERNEL; SVSM guests need >= $MIN_KERNEL"

    # Kernel config checks (SVSM vTPM driver, SNP guest driver)
    local cfg
    cfg=$(sudo virt-cat -a "$BASE_OS_IMG" "/boot/config-$GUEST_KERNEL_VER" 2>/dev/null || true)
    if [[ -z "$cfg" ]]; then
        warn "could not read /boot/config-$GUEST_KERNEL_VER; skipping config checks"
    else
        for opt in CONFIG_TCG_SVSM CONFIG_SEV_GUEST CONFIG_AMD_MEM_ENCRYPT CONFIG_DM_VERITY CONFIG_SQUASHFS CONFIG_OVERLAY_FS; do
            local line; line=$(grep -E "^$opt=" <<<"$cfg" || true)
            if [[ -n "$line" ]]; then echo "  $line"; else warn "$opt not set in guest kernel config"; fi
        done
    fi

    # The initrd must carry tpm_svsm / sev-guest (see 90-svsm.conf in stage 1)
    local dconf
    dconf=$(sudo virt-cat -a "$BASE_OS_IMG" /etc/dracut.conf.d/90-svsm.conf 2>/dev/null || true)
    if [[ -n "$dconf" ]]; then
        echo "  initrd config (90-svsm.conf):"; grep -v '^#' <<<"$dconf" | sed 's/^/    /'
        grep -q 'libtss2-rc' <<<"$dconf" || warn "no libtss2 libraries in the initrd config: the initrd PCR units may still be skipped"
        grep -q 'systemd-tpm2-generator' <<<"$dconf" || warn "systemd-tpm2-generator not in the initrd: systemd.tpm2_wait=1 has no effect there"
        grep -q 'systemd-veritysetup' <<<"$dconf" || warn "systemd-veritysetup not in the initrd config: ROOTFS_MODE=verity cannot boot"
        grep -q '^hostonly="no"' <<<"$dconf" || warn "host-only initrd: it waits for the build image's disks, so ROOTFS_MODE=verity hangs"
    else
        warn "image has no /etc/dracut.conf.d/90-svsm.conf. Rebuild: rm base-os.img uki.efi"
    fi

    # systemd needs libtss2-esys/-rc/-mu for its own TPM2 support (pcrextend, pcrphase)
    local libs
    libs=$(sudo virt-ls -a "$BASE_OS_IMG" /usr/lib/x86_64-linux-gnu 2>/dev/null || true)
    for l in libtss2-esys.so.0 libtss2-rc.so.0 libtss2-mu.so.0; do
        if grep -qx "$l" <<<"$libs"; then echo "  $l present"; else warn "$l missing in the base image (systemd TPM2 support incomplete)"; fi
    done

    # If they are modules (=m), make sure the .ko files are actually in the image
    local modlist
    modlist=$(sudo virt-ls -R -a "$BASE_OS_IMG" "/lib/modules/$GUEST_KERNEL_VER" 2>/dev/null || true)
    local mod opt
    for pair in tpm_svsm:CONFIG_TCG_SVSM sev-guest:CONFIG_SEV_GUEST dm-verity:CONFIG_DM_VERITY overlay:CONFIG_OVERLAY_FS; do
        mod="${pair%%:*}"; opt="${pair##*:}"
        if grep -qE "^$opt=y" <<<"$cfg"; then
            echo "  $mod built into the kernel"
        elif grep -q "/$mod\.ko" <<<"$modlist"; then
            echo "  module $mod present"
        else
            warn "$mod is neither built in nor present as a module"
        fi
    done
}

stage_sysext() {
    log "[3/7] systemd-sysext payload + dm-verity"
    local manifest="$SYSEXT_ROOT/usr/lib/svsm-sysext/MANIFEST"
    [[ -f "$manifest" ]] || die "no $manifest; run $SVSM_TEST/provision-sysext.sh first"
    if need "$WORKDIR/$EXT_NAME.raw" || need "$WORKDIR/extensions.img" \
       || [[ "$manifest" -nt "$WORKDIR/$EXT_NAME.raw" ]]; then
        # Must match the guest's os-release, or systemd-sysext refuses it
        grep -q "VERSION_ID=\"$UBUNTU_VERSION_ID\"" \
            "$SYSEXT_ROOT/usr/lib/extension-release.d/extension-release.$EXT_NAME" \
            || die "extension-release.$EXT_NAME does not say VERSION_ID=\"$UBUNTU_VERSION_ID\""

        mksquashfs "$SYSEXT_ROOT" "$WORKDIR/$EXT_NAME.raw" -noappend -quiet -all-root
        veritysetup format "$WORKDIR/$EXT_NAME.raw" "$WORKDIR/$EXT_NAME.verity" > "$WORKDIR/verity_info.txt"
        awk '/Root hash:/ {print $3}' "$WORKDIR/verity_info.txt" | tr -d '\n' > "$WORKDIR/$EXT_NAME.roothash"
        echo "sysext: $(du -h "$WORKDIR/$EXT_NAME.raw" | cut -f1), root hash $(cat "$WORKDIR/$EXT_NAME.roothash")"
        echo "Contents: $(ls "$SYSEXT_ROOT/usr/bin" | tr '\n' ' ')"

        # extensions disk: sysext + verity + roothash + a copy of the MANIFEST
        local mb
        mb=$(( ( $(stat -c %s "$WORKDIR/$EXT_NAME.raw") + $(stat -c %s "$WORKDIR/$EXT_NAME.verity") ) / 1048576 + 32 ))
        dd if=/dev/zero of="$WORKDIR/extensions.img" bs=1M count="$mb" status=none
        mkfs.ext4 -q -F "$WORKDIR/extensions.img"
        mkdir -p "$WORKDIR/mnt_ext"
        sudo mount -o loop "$WORKDIR/extensions.img" "$WORKDIR/mnt_ext"
        sudo cp "$WORKDIR/$EXT_NAME.raw" "$WORKDIR/$EXT_NAME.verity" "$WORKDIR/$EXT_NAME.roothash" "$WORKDIR/mnt_ext/"
        sudo cp "$manifest" "$WORKDIR/mnt_ext/$EXT_NAME.MANIFEST"
        sudo umount "$WORKDIR/mnt_ext"
        rmdir "$WORKDIR/mnt_ext"
    else
        echo "Using existing extensions.img (root hash $(cat "$WORKDIR/$EXT_NAME.roothash" 2>/dev/null || echo '?'))"
    fi
}

# Pack a prepared root tree into: squashfs (data) + dm-verity hash tree + one
# GPT disk with partition UUIDs derived from the root hash. Arguments: tree dir.
# Writes ROOTFS_SQFS, ROOTFS_VERITY, ROOTFS_ROOTHASH, ROOTFS_IMG (+ rootfs.info).
build_rootfs_disk() {
    local tree="$1"
    rm -f "$ROOTFS_SQFS" "$ROOTFS_VERITY" "$ROOTFS_ROOTHASH" "$ROOTFS_IMG" "$ROOTFS_IMG.tmp"

    # 1. squashfs. Owners, modes and xattrs are kept (no -all-root: this is a
    #    whole OS). -all-time/-mkfs-time give every file and the superblock
    #    the same timestamp, so the same tree always gives the same bytes
    #    (mksquashfs >= 4.4 is otherwise deterministic). It pads to 4 KiB,
    #    which dm-verity needs (4 KiB data blocks).
    sudo mksquashfs "$tree" "$ROOTFS_SQFS" -noappend -quiet -no-progress -comp "$ROOTFS_COMP" -xattrs \
        -mkfs-time "$ROOTFS_EPOCH" -all-time "$ROOTFS_EPOCH"
    sudo chown "$(id -u):$(id -g)" "$ROOTFS_SQFS"
    local dsz; dsz=$(stat -c %s "$ROOTFS_SQFS")
    (( dsz % 4096 == 0 )) || die "squashfs size $dsz is not a multiple of 4096"

    # 2. dm-verity. veritysetup picks a RANDOM salt (and superblock UUID) by
    #    default, and the salt goes into every hash, so the same data would get
    #    a different root hash on every build. A salt derived from the data
    #    keeps the root hash a pure function of the filesystem (E13).
    local salt; salt=$(sha256sum "$ROOTFS_SQFS" | cut -c1-64)
    veritysetup format "$ROOTFS_SQFS" "$ROOTFS_VERITY" \
        --salt="$salt" --uuid="$(fmt_uuid "${salt:32:32}")" > "$WORKDIR/rootfs-verity-info.txt"
    awk '/Root hash:/ {print $3}' "$WORKDIR/rootfs-verity-info.txt" | tr -d '\n' > "$ROOTFS_ROOTHASH"
    local rh; rh=$(cat "$ROOTFS_ROOTHASH")
    [[ "$rh" =~ ^[0-9a-f]{64}$ ]] || die "could not read a sha256 root hash from veritysetup"

    # 3. One GPT disk. The generator finds the data partition by the UUID
    #    made of the first 128 bits of roothash=, the hash partition by the
    #    last 128 bits, so the UKI command line needs nothing else.
    #    Partition sizes = file sizes exactly; starts aligned to 1 MiB.
    local data_uuid hash_uuid disk_uuid
    data_uuid=$(fmt_uuid "${rh:0:32}")
    hash_uuid=$(fmt_uuid "${rh:32:32}")
    disk_uuid=$(fmt_uuid "$(printf '%s' "disk-$rh" | sha256sum | cut -c1-32)")   # fixed, but different from both partitions
    local hsz; hsz=$(stat -c %s "$ROOTFS_VERITY")
    local ds=$(( dsz / 512 )) hs=$(( (hsz + 511) / 512 ))
    local dstart=2048
    local hstart=$(( (dstart + ds + 2047) / 2048 * 2048 ))
    local total=$(( (hstart + hs + 2048 + 2047) / 2048 * 2048 ))   # + room for the backup GPT
    truncate -s $(( total * 512 )) "$ROOTFS_IMG.tmp"
    sfdisk --quiet --no-reread --no-tell-kernel "$ROOTFS_IMG.tmp" <<EOF
label: gpt
label-id: $disk_uuid
unit: sectors
first-lba: 2048
start=$dstart, size=$ds, type=$GPT_TYPE_ROOT, uuid=$data_uuid, name="root-x86-64"
start=$hstart, size=$hs, type=$GPT_TYPE_ROOT_VERITY, uuid=$hash_uuid, name="root-x86-64-verity"
EOF
    dd if="$ROOTFS_SQFS"   of="$ROOTFS_IMG.tmp" bs=4M oflag=seek_bytes seek=$(( dstart * 512 )) conv=notrunc,sparse status=none
    dd if="$ROOTFS_VERITY" of="$ROOTFS_IMG.tmp" bs=4M oflag=seek_bytes seek=$(( hstart * 512 )) conv=notrunc,sparse status=none

    # 4. Self-checks before the disk is accepted: both partitions hold exactly
    #    the files, and the hash tree verifies the data against the root hash.
    cmp -s -n "$dsz" -i "0:$(( dstart * 512 ))" "$ROOTFS_SQFS" "$ROOTFS_IMG.tmp"   || die "data partition does not match rootfs.squashfs"
    cmp -s -n "$hsz" -i "0:$(( hstart * 512 ))" "$ROOTFS_VERITY" "$ROOTFS_IMG.tmp" || die "hash partition does not match rootfs.verity"
    veritysetup verify "$ROOTFS_SQFS" "$ROOTFS_VERITY" "$rh" || die "veritysetup verify failed"
    mv "$ROOTFS_IMG.tmp" "$ROOTFS_IMG"

    {
        echo "root hash:       $rh"
        echo "data partition:  PARTUUID=$data_uuid  ($dsz bytes, type root x86-64)"
        echo "hash partition:  PARTUUID=$hash_uuid  ($hsz bytes, type root verity x86-64)"
        echo "disk GUID:       $disk_uuid"
        echo "salt:            $salt  (sha256 of rootfs.squashfs)"
        echo "squashfs:        comp $ROOTFS_COMP, all files at epoch $ROOTFS_EPOCH"
        echo "built:           $(date -Iseconds) by script-svsm.sh (layout $IMAGE_LAYOUT)"
    } > "$WORKDIR/rootfs.info"
    echo "rootfs: squashfs $(numfmt --to=iec "$dsz") + hash tree $(numfmt --to=iec "$hsz") -> $(basename "$ROOTFS_IMG")"
    echo "root hash $rh"
    echo "  data PARTUUID $data_uuid / hash PARTUUID $hash_uuid"
}

stage_rootfs() {
    log "[4/7] Read-only root filesystem (squashfs + dm-verity, one GPT disk)"
    if [[ "$ROOTFS_MODE" != verity ]]; then
        echo "ROOTFS_MODE=$ROOTFS_MODE: skipped (the writable base-os.img is the root)"
        return
    fi
    if ! need "$ROOTFS_IMG" && [[ -s "$ROOTFS_ROOTHASH" && ! "$BASE_OS_IMG" -nt "$ROOTFS_IMG" ]]; then
        echo "Using existing $(basename "$ROOTFS_IMG") (root hash $(cat "$ROOTFS_ROOTHASH"))"
        return
    fi

    # 1. Copy every file of the finished base image out, with numeric owners,
    #    modes and xattrs (file capabilities, e.g. ping). No POSIX ACLs:
    #    squashfs can't store them (only user./trusted./security. xattrs);
    #    systemd-tmpfiles sets the few it wants (journal) at runtime.
    #    guestfish -i mounts the image's /, /boot and /boot/efi like the guest would.
    local tree="$WORKDIR/rootfs-tree" tarball="$WORKDIR/rootfs.tar"
    sudo rm -rf "$tree" "$tarball"
    mkdir -p "$tree"
    echo "Extracting the root tree from $(basename "$BASE_OS_IMG") ..."
    sudo guestfish --ro -a "$BASE_OS_IMG" -i tar-out / "$tarball" numericowner:true xattrs:true
    sudo tar -C "$tree" --numeric-owner --xattrs --xattrs-include='*' -xpf "$tarball"
    sudo rm -f "$tarball"

    # 2. Turn the writable cloud image into a read-only image:
    #    - /boot and /boot/efi stay as empty directories: kernel and initrd
    #      live in the UKI, and the BOOT/UEFI partitions don't exist here.
    #    - fstab: no entries. The cloud image's three LABEL= lines (root,
    #      BOOT, UEFI) would make systemd wait for partitions that don't exist.
    #    - machine-id empty: systemd makes a fresh one per boot (in the RAM
    #      overlay). So PCR 15 differs per boot and is NOT a reference value.
    #    - build-time state out (logs, random seed, temp files, the build date
    #      in the marker): it isn't needed, and it makes rebuilds differ.
    sudo find "$tree/boot" -mindepth 1 -delete
    printf '%s\n' "# Read-only dm-verity root (script-svsm.sh, ROOTFS_MODE=verity, layout $IMAGE_LAYOUT)." \
                  "# The initrd opens /dev/mapper/root from roothash= on the UKI command line;" \
                  "# systemd.volatile=overlay puts a RAM overlay on top. Nothing to mount here." \
        | sudo tee "$tree/etc/fstab" >/dev/null
    sudo truncate -s 0 "$tree/etc/machine-id"
    sudo find "$tree/var/log" -type f -delete
    sudo find "$tree/tmp" "$tree/var/tmp" -mindepth 1 -delete
    sudo rm -f "$tree/var/lib/systemd/random-seed" "$tree/var/cache/apt/pkgcache.bin" "$tree/var/cache/apt/srcpkgcache.bin"
    sudo sed -i '/^built by /d' "$tree/etc/svsm-guest-built"
    echo "rootfs=verity-squashfs" | sudo tee -a "$tree/etc/svsm-guest-built" >/dev/null

    # 3. squashfs + verity + GPT disk
    build_rootfs_disk "$tree"
    if [[ "$KEEP_TREE" == 1 ]]; then echo "Kept $tree (KEEP_TREE=1)"; else sudo rm -rf "$tree"; fi
}

stage_uki() {
    log "[5/7] Unified kernel image from the guest kernel ($ROOTFS_MODE root)"
    local cmdline="$UKI_CMDLINE"
    if [[ "$ROOTFS_MODE" == verity ]]; then
        [[ -s "$ROOTFS_ROOTHASH" ]] || die "no $ROOTFS_ROOTHASH; stage 4 must run first"
        cmdline="$cmdline roothash=$(cat "$ROOTFS_ROOTHASH")"
    fi
    # Rebuild when missing, when the base image (and so its initrd) is newer,
    # or when the command line changed (e.g. a new root hash). The command
    # line used is kept next to the UKI.
    if need "$UKI_EFI" || [[ "$BASE_OS_IMG" -nt "$UKI_EFI" ]] \
       || [[ "$(cat "$UKI_EFI.cmdline" 2>/dev/null)" != "$cmdline" ]]; then
        local kdir="$WORKDIR/guest-kernel"
        rm -rf "$kdir"; mkdir -p "$kdir"
        sudo virt-copy-out -a "$BASE_OS_IMG" \
            "/boot/vmlinuz-$GUEST_KERNEL_VER" \
            "/boot/initrd.img-$GUEST_KERNEL_VER" \
            /usr/lib/os-release \
            "$kdir/"
        sudo chown -R "$(id -u):$(id -g)" "$kdir"
        ukify build \
            --linux="$kdir/vmlinuz-$GUEST_KERNEL_VER" \
            --initrd="$kdir/initrd.img-$GUEST_KERNEL_VER" \
            --cmdline="$cmdline" \
            --os-release="@$kdir/os-release" \
            --uname="$GUEST_KERNEL_VER" \
            --output="$UKI_EFI"
        printf '%s' "$cmdline" > "$UKI_EFI.cmdline"
        echo "$(basename "$UKI_EFI"): sha256 $(sha256sum "$UKI_EFI" | cut -c1-16)…, cmdline: $cmdline"
        echo "New UKI = new PCR 4 (and PCR 11): update ~/svsm_test/svsm-check/policy.json after the first boot."
    else
        echo "Using existing $(basename "$UKI_EFI") (cmdline: $cmdline)"
    fi
}

stage_esp() {
    log "[6/7] EFI system partition with the UKI at \\EFI\\BOOT\\BOOTX64.EFI"
    if need "$ESP_IMG" || [[ "$UKI_EFI" -nt "$ESP_IMG" ]]; then
        dd if=/dev/zero of="$ESP_IMG" bs=1M count=128 status=none
        parted -s "$ESP_IMG" mklabel gpt mkpart ESP fat32 1MiB 100% set 1 esp on
        LOOP_DEV=$(sudo losetup -Pf --show "$ESP_IMG")
        sudo mkfs.fat -F32 "${LOOP_DEV}p1" >/dev/null
        mkdir -p "$WORKDIR/mnt_esp"
        sudo mount "${LOOP_DEV}p1" "$WORKDIR/mnt_esp"
        sudo mkdir -p "$WORKDIR/mnt_esp/EFI/BOOT"
        sudo cp "$UKI_EFI" "$WORKDIR/mnt_esp/EFI/BOOT/BOOTX64.EFI"
        sudo umount "$WORKDIR/mnt_esp"
        rmdir "$WORKDIR/mnt_esp"
        sudo losetup -d "$LOOP_DEV"; LOOP_DEV=""
    else
        echo "Using existing $(basename "$ESP_IMG")"
    fi
}

stage_launch() {
    log "[7/7] Launching the SEV-SNP guest on COCONUT-SVSM ($ROOTFS_MODE root)"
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
    for f in "$root_img" "$ESP_IMG" "$WORKDIR/extensions.img"; do
        [[ -f "$f" ]] || die "missing $f (run '$0 build' first)"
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
        net=(-netdev "user,id=net0,hostfwd=tcp::${SSH_PORT}-:22"
             -device virtio-net-pci,netdev=net0,iommu_platform=on,romfile=)
        echo "Network: user-mode, ssh -p $SSH_PORT root@localhost"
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
    echo "  mount /dev/vdc /var/lib/extensions && systemd-sysext merge && hello-ext"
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
        -drive file="$WORKDIR/extensions.img",if=none,id=ext,format=raw \
        -device virtio-blk-pci,drive=ext \
        "${net[@]}" \
        -debugcon file:"$WORKDIR/ovmf-debug.log" -global isa-debugcon.iobase=0x402 \
        -nographic -serial mon:stdio
}

# -------------------------------------------------------------------- main ---
[[ -d "$SVSM_TEST" ]] || die "$SVSM_TEST does not exist (set SVSM_TEST=...)"
mkdir -p "$WORKDIR"
cd "$WORKDIR"
case "$MODE" in
    build|all)
        check_tools qemu-img virt-customize virt-ls virt-cat virt-copy-out guestfish wget \
                    mksquashfs veritysetup ukify parted sfdisk mkfs.fat mkfs.ext4 losetup
        stage_base_os
        stage_check_kernel
        stage_sysext
        stage_rootfs
        stage_uki
        stage_esp
        [[ "$MODE" == all ]] && stage_launch
        ;;
    launch)
        stage_launch
        ;;
    *)
        die "usage: $0 [all|build|launch]"
        ;;
esac
