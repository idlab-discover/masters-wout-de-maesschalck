#!/bin/bash
# =============================================================================
# build-image.sh -- ROLE: OS VENDOR (the Canonical stand-in).
#
# Builds what a vendor would ship and publish, from the Ubuntu 26.04 cloud
# image: a generic, read-only, dm-verity-protected root filesystem and a
# Unified Kernel Image (UKI) whose command line carries only roothash=<hex>.
# Then writes vendor-reference.json: the reference values for this build,
# derived from the build's own files (no booted VM needed).
#
# It knows nothing about developers, sysexts, add-ons, QEMU or the SVSM,
# except for two things the vendor image must offer: the attestation agent
# (Keylime push-model agent, enabled at boot) and a retry loop that hands SVSM
# evidence to the verifier when it asks for it (nonce from the verifier). Both
# live in the read-only root, so the root hash, and with it PCR 4, covers them.
# WHERE the verifier is (its URL, the registrar's address, the evidence URL) is NOT
# in this image: the developer's add-on carries it (svsm.verifier_url=, svsm.registrar=,
# svsm.evidence_url=) and configure-verifier.sh turns it into the agent's settings at boot.
# The developer's sysext is mounted + merged automatically if it is attached
# (label svsm-ext); it carries only developer software. The disk is a LUKS2
# container. WHAT is merged is pinned by the measured kernel command line (step
# 3b, 2026-11-02): the developer's UKI add-on carries svsm.sysext_roothash= and
# svsm.kbs_url=, and the guest opens the sysext's dm-verity device with that
# hash. The LUKS key comes from the developer's key broker (KBS) at that URL
# (step 4, kbs-get-key.sh): it is released only to this VM's SVSM-attested vTPM
# while Keylime reports it as PASS, encrypted to a key pair made in this boot.
# The vendor image holds neither value (build-addon.sh makes the add-on).
# No fallback to the sidecar or a plain mount.
#
#   INPUTS    the Ubuntu cloud image (downloaded if missing)
#             debs/base/*.deb   packages systemd needs at boot (fetched by
#                               provision-sysext.sh: a known coupling, see its header)
#             the Keylime push agent binary, the verifier's CA certificate and
#             collect-svsm-evidence.sh (VENDOR_AGENT=0 builds without them)
#   OUTPUTS   (in WORKDIR; names shared with the other scripts via common.sh)
#             base-os.img             writable build image (intermediate)
#             rootfs.img              GPT disk: squashfs + dm-verity hash tree
#             rootfs.roothash         the one reference value of the root fs
#             uki-verity.efi (+ .cmdline)   the UKI the firmware will load
#             vendor-reference.json   what the vendor publishes
#
# Every stage is skipped when its output exists. FORCE=1 rebuilds everything:
# a new base image means a new initrd, which is never byte-identical, so the
# UKI changes and so do PCR 4 / PCR 11 (update verifier/policy.json).
#
# Usage:   build-image.sh [build|reference]
#            build      (default) all stages
#            reference  only rewrite vendor-reference.json from existing outputs
# Settings (environment or scripts/local.env): see common.sh, plus
#   BASE_OS_SIZE ROOT_PASSWORD NETCFG ROOTFS_MODE ROOTFS_COMP ROOTFS_EPOCH KEEP_TREE
#   VENDOR_AGENT KEYLIME_AGENT_BIN KEYLIME_CA_CERT KEYLIME_AGENT_UUID COLLECTOR_SRC
#   (the verifier name, the registrar address and the evidence URL are settings of build-addon.sh now)
# =============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
. "$SCRIPT_DIR/common.sh"

MODE="${1:-build}"

# ------------------------------------------------------------------ config ---
BASE_OS_SIZE="${BASE_OS_SIZE:-10G}"
ROOT_PASSWORD="${ROOT_PASSWORD:-toor}"        # test bed only: a vendor image would have none
NETCFG="${NETCFG:-$WORKDIR/01-netcfg.yaml}"   # generated if missing
MIN_KERNEL="6.16"
IMAGE_LAYOUT="6"   # bump when stage 1 changes; older images are refused
                   # 5: initrd also gets dm-verity, overlay, systemd-veritysetup, volatile-root
                   # 6: generic (non-hostonly) initrd: no build-VM disks baked in

ROOTFS_COMP="${ROOTFS_COMP:-zstd}"            # squashfs compressor (guest kernel: zlib, xz, zstd built in)
ROOTFS_EPOCH="${ROOTFS_EPOCH:-1767225600}"    # fixed timestamp for every file (2026-01-01 UTC): reproducible squashfs
KEEP_TREE="${KEEP_TREE:-0}"                   # 1 = keep the extracted rootfs-tree/ for inspection
# GPT partition types from the Discoverable Partitions Specification (x86-64)
GPT_TYPE_ROOT="4F68BCE3-E8CD-4DB1-96E7-FBCAF984B709"          # Linux root (x86-64)
GPT_TYPE_ROOT_VERITY="2C7357ED-EBD2-46D9-AEC1-23D437EC2BF5"   # Linux root verity (x86-64)

GUEST_KERNEL_VER=""   # set by stage_check_kernel

# Attestation agent inside the vendor image. The vendor ships a generic agent; the deployment-specific
# values (verifier URL, registrar address, evidence URL) come from the measured UKI add-on
# (build-addon.sh) and are written to /run/keylime/agent.conf at boot by configure-verifier.sh.
# Still baked into the root (TEST-BED SHORTCUTS): the agent UUID, and the verifier's CA certificate:
# the test bed's verifier uses a private CA. A real deployment gives the verifier a publicly trusted
# certificate; the agent (native-tls) checks it against the system CA store of this root, so the
# developer provides no CA at all and the baked file is just an extra trusted certificate.
VENDOR_AGENT="${VENDOR_AGENT:-1}"
KEYLIME_AGENT_BIN="${KEYLIME_AGENT_BIN-$SVSM_TEST/rust-keylime/target/release/keylime_push_model_agent}"
# The verifier's CA certificate: created on the verifier's first start. It is a
# public certificate; in the root fs it becomes a measured trust anchor.
KEYLIME_CA_CERT="${KEYLIME_CA_CERT:-$SVSM_TEST/keylime-state/cv_ca/cacert.crt}"
# Fixed agent UUID: Keylime's default, also used by keylime_tenant without -u.
KEYLIME_AGENT_UUID="${KEYLIME_AGENT_UUID:-d432fbb3-d2f1-4a97-9ef7-75bd81c00000}"
# The KBS URL, the verifier URL, the registrar address and the evidence URL are NOT part of this image: they come
# from the measured UKI add-on (svsm.kbs_url=, svsm.verifier_url=, svsm.registrar=, svsm.evidence_url=;
# build-addon.sh), so changing them does not change the root hash or PCR 4. The clients that use them
# (kbs-get-key.sh, configure-verifier.sh, the agent) are part of this image: they are the same for every developer.
COLLECTOR_SRC="${COLLECTOR_SRC:-}"           # default: search, see find_collector
ROOTFS_STAMP="$WORKDIR/rootfs.inputs"        # hash of everything that went into the root tree
COMPONENTS_JSON="$WORKDIR/vendor-components.json"

# ------------------------------------------------------------------ stages ---
stage_base_os() {
    log "[1/5] Guest base image (Ubuntu $UBUNTU_VERSION_ID)"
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
        || die "no .debs in $DEB_BASE; run $SCRIPT_DIR/provision-sysext.sh first"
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
    log "[2/5] Checking the guest kernel"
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
    for pair in tpm_svsm:CONFIG_TCG_SVSM sev-guest:CONFIG_SEV_GUEST dm-verity:CONFIG_DM_VERITY dm-crypt:CONFIG_DM_CRYPT overlay:CONFIG_OVERLAY_FS; do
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
        echo "built:           $(date -Iseconds) by build-image.sh (layout $IMAGE_LAYOUT)"
    } > "$WORKDIR/rootfs.info"
    echo "rootfs: squashfs $(numfmt --to=iec "$dsz") + hash tree $(numfmt --to=iec "$hsz") -> $(basename "$ROOTFS_IMG")"
    echo "root hash $rh"
    echo "  data PARTUUID $data_uuid / hash PARTUUID $hash_uuid"
}

# The evidence collector is the same script the verifier's gate used to hand
# out by hand (verifier/collect-svsm-evidence.sh). Search order: COLLECTOR_SRC,
# next to the scripts, the repo's verifier/ folder, the host's svsm-check/.
find_collector() {
    local c
    for c in "$COLLECTOR_SRC" "$SCRIPT_DIR/collect-svsm-evidence.sh" \
             "$SCRIPT_DIR/../verifier/collect-svsm-evidence.sh" \
             "$SVSM_TEST/svsm-check/collect-svsm-evidence.sh"; do
        if [[ -n "$c" && -f "$c" ]]; then echo "$c"; return; fi
    done
}

check_agent_inputs() {
    [[ "$VENDOR_AGENT" == 1 ]] || return 0
    [[ -x "$KEYLIME_AGENT_BIN" ]] \
        || die "no Keylime push agent at '$KEYLIME_AGENT_BIN' (cargo build --release --bin keylime_push_model_agent in rust-keylime, or VENDOR_AGENT=0 to build an image without it)"
    [[ -f "$KEYLIME_CA_CERT" ]] \
        || die "no verifier CA at $KEYLIME_CA_CERT (start keylime_verifier once first, or set KEYLIME_CA_CERT)"
    [[ -n "$(find_collector)" ]] \
        || die "collect-svsm-evidence.sh not found (set COLLECTOR_SRC=/path/to/collect-svsm-evidence.sh)"
}

# One hash over everything that goes into the root tree besides the base image:
# the next run reuses rootfs.img only if it is unchanged (the base-image
# timestamp alone would not notice a new agent binary or a changed script).
rootfs_inputs_stamp() {
    {
        echo "agent=$VENDOR_AGENT"
        if [[ "$VENDOR_AGENT" == 1 ]]; then
            sha256sum "$KEYLIME_AGENT_BIN" "$KEYLIME_CA_CERT" "$(find_collector)"
            echo "$KEYLIME_AGENT_UUID"
        fi
        sha256sum "$SCRIPT_DIR/build-image.sh"
    } | sha256sum | cut -c1-64
}

# Every shared library the agent links must be in the (measured) root tree
# itself. One that only the developer's sysext provides would be loaded from
# the unmeasured extensions disk, and the agent would fail (exit 127) in the
# window before the sysext is merged. Checked on the finished tree.
check_agent_libs() {
    local tree="$1" so d found missing=()
    command -v readelf >/dev/null || { warn "readelf not found (binutils): agent library check skipped"; return 0; }
    while IFS= read -r so; do
        [[ -n "$so" ]] || continue
        found=0
        for d in usr/lib/x86_64-linux-gnu usr/lib64 usr/lib; do
            if [[ -e "$tree/$d/$so" || -L "$tree/$d/$so" ]]; then found=1; break; fi
        done
        ((found)) || missing+=("$so")
    done < <(readelf -d "$KEYLIME_AGENT_BIN" | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p')
    ((${#missing[@]} == 0)) || die "the agent links libraries that are not in the root tree: ${missing[*]}
  Add their packages to BASE_PKGS in provision-sysext.sh (not the sysext: it is not measured), then: rm base-os.img, build-sysext.sh all, build-image.sh"
    echo "Agent libraries all present in the root tree"
}

# Put the attestation pieces into the vendor root tree ($1). Everything goes
# under /usr (vendor territory), enabled by a symlink in
# /usr/lib/systemd/system/multi-user.target.wants/ (what a vendor preset does).
#   keylime_push_model_agent + agent.conf + cacert.crt   the agent, its fixed settings and its trust anchor
#   configure-verifier.sh                                verifier / registrar / evidence URL from the measured cmdline
#   collect-svsm-evidence.sh + evidence-loop.sh          SVSM evidence on the verifier's request
#   merge-extensions.sh                                  mount + merge the developer's sysext
#   kbs-get-key.sh                                       get its LUKS key from the developer's KBS
# The units are written into a scratch overlay first and copied in as root.
install_attestation() {
    local tree="$1" ov="$WORKDIR/vendor-overlay" collector
    collector=$(find_collector)
    check_agent_libs "$tree"
    # kbs-get-key.sh makes an RSA key pair and decrypts the released key with the openssl CLI: it must be
    # in the measured root (not in the sysext, which is what it unlocks).
    [[ -x "$tree/usr/bin/openssl" ]] \
        || die "no /usr/bin/openssl in the root tree: kbs-get-key.sh needs it (add the openssl package to BASE_PKGS in provision-sysext.sh)"
    rm -rf "$ov"
    mkdir -p "$ov/usr/bin" "$ov/usr/lib/keylime" "$ov/usr/lib/svsm" \
             "$ov/usr/lib/systemd/system/multi-user.target.wants"
    install -m 0755 "$KEYLIME_AGENT_BIN" "$ov/usr/bin/keylime_push_model_agent"
    install -m 0644 "$KEYLIME_CA_CERT"   "$ov/usr/lib/keylime/cacert.crt"
    install -m 0755 "$collector"         "$ov/usr/lib/svsm/collect-svsm-evidence.sh"

    # Option names checked in rust-keylime v0.2.10 (keylime/src/config/base.rs).
    # run_as = "": the agent runs as root (default "keylime:tss" needs that
    # user and group in the image).
    cat > "$ov/usr/lib/keylime/agent.conf" <<EOF
# The vendor's part of the agent's settings. verifier_url, registrar_ip and registrar_port are NOT here:
# configure-verifier.sh appends them (from the measured add-on) and writes the result to
# /run/keylime/agent.conf, which is the file the agent unit reads. kbs-get-key.sh reads the uuid from here.
[agent]
uuid = "$KEYLIME_AGENT_UUID"
verifier_tls_ca_cert = "/usr/lib/keylime/cacert.crt"
# E27: retry delay after a FAILED attestation (before enrollment); enrolled, the verifier's interval applies
attestation_interval_seconds = 2
keylime_dir = "/var/lib/keylime"
run_as = ""
tpm_hash_alg = "sha256"
tpm_encryption_alg = "rsa"
tpm_signing_alg = "rsassa"
EOF

    # Unit based on rust-keylime's dist/systemd/system/keylime_push_model_agent.service.
    # Requires=svsm-verifier-config.service: the agent starts only when the measured command line has given
    # the verifier's address (that unit's script also maps the verifier's TLS name to the slirp host in
    # /etc/hosts: RAM overlay, per boot). Without the add-on there is no agent: no silent default.
    # After=tpm2.target: with systemd.tpm2_wait=1 the TPM device exists by then.
    cat > "$ov/usr/lib/systemd/system/keylime-push-agent.service" <<EOF
[Unit]
Description=Keylime push-model agent (thesis test)
After=network-online.target tpm2.target svsm-verifier-config.service
Wants=network-online.target
Requires=svsm-verifier-config.service
ConditionPathExists=/dev/tpmrm0
Conflicts=keylime_agent.service

[Service]
Environment=KEYLIME_AGENT_CONFIG=/run/keylime/agent.conf
Environment=TCTI=device:/dev/tpmrm0
Environment=RUST_LOG=keylime_push_model_agent=info,keylime=info
StateDirectory=keylime
ExecStart=/usr/bin/keylime_push_model_agent
Restart=on-failure
RestartSec=30s

[Install]
WantedBy=multi-user.target
EOF

    # Verifier settings from the MEASURED command line (2026-11-17). The agent and the evidence loop start only
    # after this unit has written their settings from the developer's add-on:
    #   svsm.verifier_url=https://<name>:<port>   the Keylime verifier (https only; its certificate is checked)
    #   svsm.registrar=<host>:<port>              the Keylime registrar
    #   svsm.evidence_url=http(s)://<host>[:port] where the guest fetches the verifier's nonce and uploads evidence
    # Missing, repeated or malformed parameters: the unit fails, nothing is written, and the units that Require
    # it do not start (no fallback to a default verifier). The validation patterns are the same as in build-addon.sh.
    cat > "$ov/usr/lib/svsm/configure-verifier.sh" <<'EOF'
#!/bin/bash
# configure-verifier.sh -- turn the MEASURED kernel command line into the verifier-specific settings, before the
# agent and the evidence loop start (svsm-verifier-config.service).
# Output: /run/keylime/agent.conf  the vendor's /usr/lib/keylime/agent.conf + verifier_url, registrar_ip, registrar_port
#         /run/svsm/verifier.env   H=<evidence url> (EnvironmentFile of svsm-evidence.service)
# TEST-BED: the verifier's TLS name is mapped to the registrar's IPv4 address in /etc/hosts (verifier and registrar run
# on the same host behind QEMU's slirp: 10.0.2.2). A real deployment resolves the name with DNS.
set -euo pipefail
BASE=/usr/lib/keylime/agent.conf
CONF=/run/keylime/agent.conf
ENVF=/run/svsm/verifier.env

say() { echo "svsm-verifier-config: $*"; }
fail() { say "REFUSED: $*" >&2; exit 1; }
rm -f "$CONF" "$ENVF" "$CONF.tmp" "$ENVF.tmp"     # never leave the settings of an earlier run behind

# Value of a /proc/cmdline parameter; it must be there exactly once.
param() {
    local v
    v=$(tr ' ' '\n' </proc/cmdline | awk -v p="$1=" 'index($0, p) == 1 { print substr($0, length(p) + 1) }')
    if [[ -z "$v" || "$v" == *$'\n'* ]]; then
        say "the kernel command line must carry $1= exactly once" >&2
        return 1
    fi
    printf '%s' "$v"
}
port_ok() { (( 10#$1 >= 1 && 10#$1 <= 65535 )); }

URL=$(param svsm.verifier_url) || fail "svsm.verifier_url missing"
REG=$(param svsm.registrar) || fail "svsm.registrar missing"
EVD=$(param svsm.evidence_url) || fail "svsm.evidence_url missing"

HOSTRE='[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?'
re="^https://($HOSTRE):([0-9]{1,5})\$"
[[ "$URL" =~ $re ]] && port_ok "${BASH_REMATCH[3]}" || fail "svsm.verifier_url must be https://host:port, got '$URL'"
VHOST=${BASH_REMATCH[1]}
re="^($HOSTRE):([0-9]{1,5})\$"
[[ "$REG" =~ $re ]] && port_ok "${BASH_REMATCH[3]}" || fail "svsm.registrar must be host:port, got '$REG'"
RHOST=${BASH_REMATCH[1]}; RPORT=${BASH_REMATCH[3]}
re="^https?://$HOSTRE(:[0-9]{1,5})?(/[A-Za-z0-9._~/-]*)?\$"
[[ "$EVD" =~ $re ]] || fail "svsm.evidence_url must be http(s)://host[:port][/path], got '$EVD'"

# TEST-BED name resolution (see the header). Only when the verifier is given by name and the registrar by IPv4 address.
IPV4='^[0-9]{1,3}(\.[0-9]{1,3}){3}$'
if [[ ! "$VHOST" =~ $IPV4 && "$RHOST" =~ $IPV4 ]]; then
    if ! awk -v h="$VHOST" '{ for (i = 2; i <= NF; i++) if ($i == h) f = 1 } END { exit !f }' /etc/hosts; then
        echo "$RHOST $VHOST" >> /etc/hosts
    fi
fi

mkdir -p /run/keylime /run/svsm
{
    cat "$BASE"
    printf '\nverifier_url = "%s"\nregistrar_ip = "%s"\nregistrar_port = %s\n' "$URL" "$RHOST" "$RPORT"
} > "$CONF.tmp"
mv "$CONF.tmp" "$CONF"
printf 'H=%s\n' "$EVD" > "$ENVF.tmp"
mv "$ENVF.tmp" "$ENVF"
say "verifier $URL, registrar $RHOST:$RPORT, evidence $EVD (from the measured command line)"
EOF
    chmod 0755 "$ov/usr/lib/svsm/configure-verifier.sh"
    cat > "$ov/usr/lib/systemd/system/svsm-verifier-config.service" <<'EOF'
[Unit]
Description=Read the verifier's address from the measured kernel command line (UKI add-on) and configure the agent and the evidence loop
After=local-fs.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/lib/svsm/configure-verifier.sh
EOF

    # Evidence: the CONTRACT is "when the verifier serves a nonce at the evidence URL (svsm.evidence_url=),
    # answer it with an SVSM report for that nonce". Until then keep polling.
    cat > "$ov/usr/lib/svsm/evidence-loop.sh" <<'EOF'
#!/bin/bash
# Poll the verifier for a nonce; when one is served, collect-svsm-evidence.sh
# fetches it, asks the SVSM for a report bound to it and uploads the result.
# Failure (no nonce served yet, verifier not running) is the normal idle state.
while true; do
    if /usr/lib/svsm/collect-svsm-evidence.sh; then
        sleep "${DONE_SLEEP:-30}"
    else
        sleep "${RETRY_SLEEP:-1}"
    fi
done
EOF
    chmod 0755 "$ov/usr/lib/svsm/evidence-loop.sh"
    cat > "$ov/usr/lib/systemd/system/svsm-evidence.service" <<EOF
[Unit]
Description=Hand SVSM attestation evidence to the verifier on request
After=network-online.target svsm-verifier-config.service
Wants=network-online.target
Requires=svsm-verifier-config.service

[Service]
EnvironmentFile=/run/svsm/verifier.env
Environment=D=/run/svsm-evidence
ExecStart=/usr/lib/svsm/evidence-loop.sh
Restart=always
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF

    # Developer sysext (step 3b, 2026-11-02). The extensions disk is found by label (not by drive
    # order). It is a LUKS2 container. WHAT is merged is pinned by the MEASURED kernel command line,
    # never by anything on the disk: the developer's UKI add-on carries
    #   svsm.sysext_roothash=<64 hex>   dm-verity root hash of the sysext (the add-on is measured: PCR 12, PCR 4)
    #   svsm.kbs_url=<url>              the developer's KBS, which releases the LUKS key (kbs-get-key.sh, step 4)
    # Missing or malformed parameters, a failed unlock or a sysext that does not match the hash: the unit
    # fails and nothing is merged (no fallback to the sidecar or to a plain mount). systemd-sysext never
    # sees the raw image: the container is mounted outside its search path and the verity device is mounted
    # as a DIRECTORY in /run/extensions (hand test E26, 2026-11-02: a wrong hash is refused at read time,
    # but `veritysetup open` still exits 0, so the status line is checked).
    cat > "$ov/usr/lib/svsm/merge-extensions.sh" <<'EOF'
#!/bin/bash
# Mount the developer's extensions disk and merge its sysext, pinned by the MEASURED kernel command line.
set -euo pipefail
DEV=/dev/disk/by-label/svsm-ext
MAP=svsm-ext                  # LUKS mapping
VMAP=svsm-ext-verity          # dm-verity mapping, opened with the measured root hash
NAME=myext                    # must equal the extension-release.<NAME> file inside the sysext
SRC=/run/svsm-ext-src         # the container's ext4 (read-only): NOT in systemd-sysext's search path
EXT=/run/extensions/$NAME     # the verified squashfs, mounted as a directory
KEY=/run/svsm-ext.key

say() { echo "svsm-sysext: $*"; }

# Undo everything this script sets up (also run first, so a restart of the unit begins from nothing).
teardown() {
    systemd-sysext unmerge >/dev/null 2>&1 || true
    if mountpoint -q "$EXT"; then umount "$EXT" || true; fi
    if [[ -e "/dev/mapper/$VMAP" ]]; then veritysetup close "$VMAP" || true; fi
    if mountpoint -q "$SRC"; then umount "$SRC" || true; fi
    if [[ -e "/dev/mapper/$MAP" ]]; then cryptsetup close "$MAP" || true; fi
    rm -f "$KEY"
}
trap 'rc=$?; rm -f "$KEY"; if (( rc != 0 )); then say "REFUSED (exit $rc): nothing merged" >&2; teardown; fi' EXIT

# Value of a /proc/cmdline parameter; it must be there exactly once.
param() {
    local v
    v=$(tr ' ' '\n' </proc/cmdline | awk -v p="$1=" 'index($0, p) == 1 { print substr($0, length(p) + 1) }')
    if [[ -z "$v" || "$v" == *$'\n'* ]]; then
        say "the kernel command line must carry $1= exactly once" >&2
        return 1
    fi
    printf '%s' "$v"
}

teardown
udevadm settle --timeout=10 || true
for _ in $(seq 1 30); do [[ -e "$DEV" ]] && break; sleep 1; done
if [[ ! -e "$DEV" ]]; then say "no extensions disk (label svsm-ext): nothing to merge"; exit 0; fi

HASH=$(param svsm.sysext_roothash)
KBS=$(param svsm.kbs_url)
[[ "$HASH" =~ ^[0-9a-f]{64}$ ]] || { say "svsm.sysext_roothash is not 64 lowercase hex digits" >&2; exit 1; }
[[ "$KBS" =~ ^https?://[^[:space:]]+$ ]] || { say "svsm.kbs_url is not an http(s) URL" >&2; exit 1; }
say "measured sysext root hash $HASH"
say "LUKS key from the KBS at $KBS (released only while Keylime reports this vTPM as PASS)"

# The KBS refuses until the verifier has enrolled this boot's agent (gate) and Keylime reports PASS, so keep
# asking. Every attempt is a new nonce, a new key pair and a new SVSM report; a refusal prints its reason.
KBS_WAIT=${KBS_WAIT:-1800}
KBS_RETRY=${KBS_RETRY:-2}
deadline=$(( SECONDS + KBS_WAIT ))
tries=0
until /usr/lib/svsm/kbs-get-key.sh "$KBS" "$KEY"; do
    tries=$(( tries + 1 ))
    (( SECONDS < deadline )) || { say "no key from the KBS after $tries attempts ($KBS_WAIT s)" >&2; exit 1; }
    sleep "$KBS_RETRY"
done
cryptsetup open --type luks2 --readonly --key-file "$KEY" "$DEV" "$MAP"
rm -f "$KEY"
mkdir -p "$SRC"
mount -t ext4 -o ro,noload "/dev/mapper/$MAP" "$SRC"
for f in "$NAME.raw" "$NAME.verity"; do
    [[ -f "$SRC/$f" ]] || { say "$f is missing on the extensions disk" >&2; exit 1; }
done
if [[ -r "$SRC/$NAME.roothash" && "$(cat "$SRC/$NAME.roothash")" != "$HASH" ]]; then
    say "note: the sidecar $NAME.roothash on the disk names another root hash; it is ignored"
fi

# An eager check of the whole image first (veritysetup verify has a reliable exit status) ...
veritysetup verify "$SRC/$NAME.raw" "$SRC/$NAME.verity" "$HASH" >/dev/null \
    || { say "the sysext does not match the measured root hash" >&2; exit 1; }
# ... then the device the kernel enforces at read time. Its exit status is 0 even for a wrong hash
# (seen 2026-11-02), so the status line decides. (Not piped into grep -q: SIGPIPE + pipefail.)
veritysetup open "$SRC/$NAME.raw" "$VMAP" "$SRC/$NAME.verity" "$HASH"
vstat=$(veritysetup status "$VMAP")
grep -Eq '^ *status: +verified' <<<"$vstat" || { say "the verity device is not 'verified'" >&2; exit 1; }

mkdir -p "$EXT"
mount -t squashfs -o ro "/dev/mapper/$VMAP" "$EXT"

# A sysext may add files, never replace vendor ones (E22, 2026-11-02: an overlay wins over the vendor root, the agent
# included). Nothing is merged yet, so /usr and /opt are still the vendor's. Directories may be shared.
over=0
while IFS= read -r -d '' f; do
    p="/${f#"$EXT"/}"
    if [[ ( -e "$p" || -L "$p" ) && ! -d "$p" ]]; then
        say "the sysext would replace the vendor file $p" >&2
        over=$((over + 1))
    fi
done < <(find "$EXT/usr" "$EXT/opt" \( -type f -o -type l \) -print0 2>/dev/null)
(( over == 0 )) || { say "refused: $over vendor file(s) would be replaced" >&2; exit 1; }

systemd-sysext merge
systemd-sysext status
say "merged $NAME (root hash $HASH)"
EOF
    chmod 0755 "$ov/usr/lib/svsm/merge-extensions.sh"

    # KBS client (step 4): one attempt per call; merge-extensions.sh retries. Protocol: verifier/kbs.py.
    cat > "$ov/usr/lib/svsm/kbs-get-key.sh" <<'EOF'
#!/bin/bash
# kbs-get-key.sh KBS_URL OUTFILE -- in the GUEST: one attempt to get the extensions-disk key from the KBS.
#
#   1. GET  $KBS_URL/kbs/v0/challenge         -> n (64 bytes, chosen by the KBS)
#   2. fresh RSA-3072 key pair (sk, pk) in RAM (/run); pk as DER SubjectPublicKeyInfo
#   3. SVSM report via configfs-tsm with inblob = SHA-512(n || pk.der): the SVSM sets
#      REPORT_DATA = SHA-512(inblob || manifest), so one AMD-signed report binds the KBS's nonce,
#      this key pair and the vTPM EK in the manifest
#   4. POST $KBS_URL/kbs/v0/key  report + manifest + pk + n + agent UUID (a gzip'ed tar)
#   5. 200: the body is the key, RSA-OAEP-SHA256-encrypted to pk -> decrypt with sk into OUTFILE
#      403: the KBS's reason is printed; exit 1 (the caller retries with a new nonce and key pair)
# The private key never leaves /run and is deleted on exit. Exit 0 only when OUTFILE holds the key.
set -euo pipefail
KBS="${1:?usage: kbs-get-key.sh KBS_URL OUTFILE}"; KBS="${KBS%/}"
OUT="${2:?usage: kbs-get-key.sh KBS_URL OUTFILE}"
TSM="${TSM:-/sys/kernel/config/tsm/report}"
AGENT_CONF="${AGENT_CONF:-/usr/lib/keylime/agent.conf}"

say() { echo "kbs: $*"; }
W=$(mktemp -d /run/svsm-kbs.XXXXXX)          # tmpfs, mode 0700
R=""
cleanup() { if [[ -n "$R" ]]; then rmdir "$R" 2>/dev/null || true; fi; rm -rf "$W"; }
trap cleanup EXIT
cd "$W"
umask 077

UUID=$(sed -n 's/^uuid *= *"\(.*\)"$/\1/p' "$AGENT_CONF" | head -n1)
[[ -n "$UUID" ]] || { say "no agent uuid in $AGENT_CONF" >&2; exit 1; }
printf '%s\n' "$UUID" > agent_uuid

curl -fsS --max-time 10 -o nonce.bin "$KBS/kbs/v0/challenge"
[[ $(stat -c %s nonce.bin) -eq 64 ]] || { say "challenge is not 64 bytes" >&2; exit 1; }

openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:3072 -out sk.pem 2>/dev/null
openssl pkey -in sk.pem -pubout -outform DER -out pk.der
cat nonce.bin pk.der | openssl dgst -sha512 -binary > inblob.bin
[[ $(stat -c %s inblob.bin) -eq 64 ]] || { say "inblob is not 64 bytes" >&2; exit 1; }

[[ -d "$TSM" ]] || mount -t configfs none /sys/kernel/config
R="$TSM/kbs-$$"
mkdir "$R"
echo svsm > "$R/service_provider"                # through the SVSM at VMPL 0: the report covers the vTPM
echo 00000000-0000-0000-0000-000000000000 > "$R/service_guid"
cat inblob.bin > "$R/inblob"
gen=$(cat "$R/generation")
cat "$R/outblob" > report.bin
cat "$R/manifestblob" > manifest.bin
[[ $(cat "$R/generation") == "$gen" ]] || { say "configfs generation changed, retry" >&2; exit 1; }
rmdir "$R"; R=""

tar czf request.tgz report.bin manifest.bin pk.der nonce.bin agent_uuid
code=$(curl -sS --max-time 60 -o reply.bin -w '%{http_code}' -H 'Content-Type: application/gzip' \
            --data-binary @request.tgz "$KBS/kbs/v0/key") || { say "KBS not reachable" >&2; exit 1; }
if [[ "$code" != 200 ]]; then
    say "HTTP $code: $(head -c 300 reply.bin | tr -d '\r' | head -n1)" >&2
    exit 1
fi
openssl pkeyutl -decrypt -inkey sk.pem -in reply.bin -out key.bin \
    -pkeyopt rsa_padding_mode:oaep -pkeyopt rsa_oaep_md:sha256 -pkeyopt rsa_mgf1_md:sha256
[[ -s key.bin ]] || { say "empty key" >&2; exit 1; }
cat key.bin > "$OUT"
say "key released by the KBS ($(stat -c %s key.bin) bytes, agent $UUID)"
EOF
    chmod 0755 "$ov/usr/lib/svsm/kbs-get-key.sh"
    # oneshot: no start timeout by default, so the unit may wait for the KBS (KBS_WAIT in the script).
    # The agent and svsm-evidence are not ordered after it, so enrollment is not blocked by the wait.
    cat > "$ov/usr/lib/systemd/system/svsm-sysext.service" <<'EOF'
[Unit]
Description=Get the extensions-disk key from the KBS, unlock it (LUKS2), verify the sysext against the measured root hash and merge it
After=local-fs.target network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
TimeoutStartSec=infinity
ExecStart=/usr/lib/svsm/merge-extensions.sh

[Install]
WantedBy=multi-user.target
EOF

    local u
    for u in keylime-push-agent svsm-evidence svsm-sysext; do
        ln -s "../$u.service" "$ov/usr/lib/systemd/system/multi-user.target.wants/$u.service"
    done

    # What the vendor ships here, for the reference document and for a human.
    local agent_sha ca_sha col_sha
    agent_sha=$(sha256sum "$KEYLIME_AGENT_BIN" | cut -d' ' -f1)
    ca_sha=$(sha256sum "$KEYLIME_CA_CERT" | cut -d' ' -f1)
    col_sha=$(sha256sum "$collector" | cut -d' ' -f1)
    cat > "$ov/usr/lib/svsm/VENDOR-MANIFEST" <<EOF
keylime_push_model_agent sha256:$agent_sha
verifier CA cacert.crt sha256:$ca_sha
collect-svsm-evidence.sh sha256:$col_sha
agent uuid $KEYLIME_AGENT_UUID (verifier, registrar and evidence URL: from the measured add-on, not in this image)
EOF
    printf '{\n  "keylime_push_model_agent_sha256": "%s",\n  "verifier_ca_sha256": "%s",\n  "collect_svsm_evidence_sha256": "%s",\n  "agent_uuid": "%s"\n}\n' \
        "$agent_sha" "$ca_sha" "$col_sha" "$KEYLIME_AGENT_UUID" > "$COMPONENTS_JSON"

    # -a keeps modes and the symlinks; no ownership: new files belong to root.
    sudo cp -a --no-preserve=ownership "$ov"/. "$tree"/
    echo "Attestation in the root fs: agent $agent_sha"
    echo "  enabled units: keylime-push-agent svsm-evidence svsm-sysext (multi-user.target.wants)"
}

stage_rootfs() {
    log "[3/5] Read-only root filesystem (squashfs + dm-verity, one GPT disk)"
    if [[ "$ROOTFS_MODE" != verity ]]; then
        echo "ROOTFS_MODE=$ROOTFS_MODE: skipped (the writable base-os.img is the root)"
        return
    fi
    check_agent_inputs
    local stamp; stamp=$(rootfs_inputs_stamp)
    if ! need "$ROOTFS_IMG" && [[ -s "$ROOTFS_ROOTHASH" && ! "$BASE_OS_IMG" -nt "$ROOTFS_IMG" ]] \
       && [[ "$(cat "$ROOTFS_STAMP" 2>/dev/null)" == "$stamp" ]]; then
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
    #    The comment text below is part of the root filesystem and so of the
    #    root hash: it is kept byte-identical to the old script-svsm.sh on
    #    purpose (rewording it would change the reference value).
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

    # 3. attestation agent, evidence loop and sysext merge (VENDOR_AGENT=0: none)
    rm -f "$COMPONENTS_JSON"
    if [[ "$VENDOR_AGENT" == 1 ]]; then
        install_attestation "$tree"
    else
        echo "VENDOR_AGENT=0: no attestation agent in this image"
    fi

    # 4. squashfs + verity + GPT disk
    build_rootfs_disk "$tree"
    echo "$stamp" > "$ROOTFS_STAMP"
    if [[ "$KEEP_TREE" == 1 ]]; then echo "Kept $tree (KEEP_TREE=1)"; else sudo rm -rf "$tree"; fi
}

stage_uki() {
    log "[4/5] Unified kernel image from the guest kernel ($ROOTFS_MODE root)"
    local cmdline="$UKI_CMDLINE"
    if [[ "$ROOTFS_MODE" == verity ]]; then
        [[ -s "$ROOTFS_ROOTHASH" ]] || die "no $ROOTFS_ROOTHASH; stage 3 must run first"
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
        echo "New UKI = new PCR 4 (and PCR 11): update verifier/policy.json after the first boot."
    else
        echo "Using existing $(basename "$UKI_EFI") (cmdline: $cmdline)"
    fi
}

stage_reference() {
    log "[5/5] Reference values to publish: vendor-reference.json"
    [[ -f "$UKI_EFI" && -f "$UKI_EFI.cmdline" ]] || die "no $UKI_EFI (+ .cmdline): run '$0 build' first"
    local args=(--out "$WORKDIR/vendor-reference.json"
                --layout "$IMAGE_LAYOUT" --ubuntu-version-id "$UBUNTU_VERSION_ID" --mode "$ROOTFS_MODE"
                --uki "$UKI_EFI" --uki-cmdline-file "$UKI_EFI.cmdline"
                --kernel-ver "$GUEST_KERNEL_VER" --kernel-dir "$WORKDIR/guest-kernel"
                --base-debs-dir "$DEB_BASE")
    if [[ "$ROOTFS_MODE" == verity ]]; then
        args+=(--rootfs-img "$ROOTFS_IMG" --roothash-file "$ROOTFS_ROOTHASH")
    fi
    if [[ -f "$COMPONENTS_JSON" ]]; then args+=(--components "$COMPONENTS_JSON"); fi
    python3 "$SCRIPT_DIR/vendor_reference.py" "${args[@]}"
}

# -------------------------------------------------------------------- main ---
enter_workdir
case "$MODE" in
    build)
        check_tools qemu-img virt-customize virt-ls virt-cat virt-copy-out guestfish wget \
                    mksquashfs veritysetup ukify sfdisk python3
        stage_base_os
        stage_check_kernel
        stage_rootfs
        stage_uki
        stage_reference
        ;;
    reference)
        check_tools virt-ls python3
        stage_check_kernel
        stage_reference
        ;;
    *)
        die "usage: $0 [build|reference]"
        ;;
esac
echo
echo "Vendor outputs in $WORKDIR: $(basename "$ROOTFS_IMG") $(basename "$UKI_EFI") vendor-reference.json"
echo "Next (developer): $SCRIPT_DIR/build-sysext.sh, then $SCRIPT_DIR/assemble-esp.sh"
