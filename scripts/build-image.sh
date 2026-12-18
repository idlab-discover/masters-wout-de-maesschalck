#!/bin/bash
# build-image.sh: OS vendor role. Builds the read-only dm-verity root (with the Keylime push agent and the guest-side
# attestation scripts) and the UKI (command line: roothash= only), then writes vendor-reference.json.
# The verifier's address, the KBS URL and the sysext root hash are not in this image: the developer's add-on has them.
# Stages are skipped when their output exists; FORCE=1 rebuilds all (a new initrd means a new PCR 4).
# Usage: build-image.sh [build|reference]
# Settings: see common.sh, plus BASE_OS_SIZE ROOT_PASSWORD NETCFG ROOTFS_MODE ROOTFS_COMP ROOTFS_EPOCH KEEP_TREE
#           VENDOR_AGENT KEYLIME_AGENT_BIN KEYLIME_CA_CERT KEYLIME_AGENT_UUID COLLECTOR_SRC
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
                   # 5: initrd with dm-verity, overlay, volatile-root; 6: generic (non-hostonly) initrd

ROOTFS_COMP="${ROOTFS_COMP:-zstd}"            # squashfs compressor (guest kernel: zlib, xz, zstd built in)
ROOTFS_EPOCH="${ROOTFS_EPOCH:-1767225600}"    # fixed timestamp for every file (2026-01-01 UTC): reproducible squashfs
KEEP_TREE="${KEEP_TREE:-0}"                   # 1 = keep the extracted rootfs-tree/ for inspection
# GPT partition types from the Discoverable Partitions Specification (x86-64)
GPT_TYPE_ROOT="4F68BCE3-E8CD-4DB1-96E7-FBCAF984B709"          # Linux root (x86-64)
GPT_TYPE_ROOT_VERITY="2C7357ED-EBD2-46D9-AEC1-23D437EC2BF5"   # Linux root verity (x86-64)

GUEST_KERNEL_VER=""   # set by stage_check_kernel

# Generic agent; its verifier settings come from the add-on at boot. Test-bed shortcut: UUID and private CA baked in.
VENDOR_AGENT="${VENDOR_AGENT:-1}"
KEYLIME_AGENT_BIN="${KEYLIME_AGENT_BIN-$SVSM_TEST/rust-keylime/target/release/keylime_push_model_agent}"
# The verifier's CA (made on the verifier's first start) becomes a measured trust anchor in the root.
KEYLIME_CA_CERT="${KEYLIME_CA_CERT:-$SVSM_TEST/keylime-state/cv_ca/cacert.crt}"
# Fixed agent UUID: Keylime's default, also used by keylime_tenant without -u.
KEYLIME_AGENT_UUID="${KEYLIME_AGENT_UUID:-d432fbb3-d2f1-4a97-9ef7-75bd81c00000}"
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
        # Refuse images from older or failed builds (no layout marker).
        if ! sudo virt-cat -a "$BASE_OS_IMG" /etc/svsm-guest-built 2>/dev/null | grep -q "^layout=$IMAGE_LAYOUT\$"; then
            die "$BASE_OS_IMG is from an incomplete or older build (no layout=$IMAGE_LAYOUT in /etc/svsm-guest-built).
  Delete it and rerun (the UKI and rootfs are rebuilt from it automatically):  rm '$BASE_OS_IMG'"
        fi
        echo "Using existing $BASE_OS_IMG ($(sudo virt-cat -a "$BASE_OS_IMG" /etc/svsm-guest-built))"
        return
    fi

    # Build into a temp file, so a failed run is never reused.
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

    # Offline customisation; packages before dracut so the initrd gets the TPM2 libraries.
    # hostonly=no: a host-only initrd waits for the build VM's disks and hangs on the verity disk.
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

# Pack a root tree into squashfs + dm-verity hash tree + one GPT disk (partition UUIDs from the root hash).
build_rootfs_disk() {
    local tree="$1"
    rm -f "$ROOTFS_SQFS" "$ROOTFS_VERITY" "$ROOTFS_ROOTHASH" "$ROOTFS_IMG" "$ROOTFS_IMG.tmp"

    # 1. squashfs with fixed timestamps: the same tree gives the same bytes.
    sudo mksquashfs "$tree" "$ROOTFS_SQFS" -noappend -quiet -no-progress -comp "$ROOTFS_COMP" -xattrs \
        -mkfs-time "$ROOTFS_EPOCH" -all-time "$ROOTFS_EPOCH"
    sudo chown "$(id -u):$(id -g)" "$ROOTFS_SQFS"
    local dsz; dsz=$(stat -c %s "$ROOTFS_SQFS")
    (( dsz % 4096 == 0 )) || die "squashfs size $dsz is not a multiple of 4096"

    # 2. dm-verity with a salt derived from the data (the default is random), so the root hash depends only on the data.
    local salt; salt=$(sha256sum "$ROOTFS_SQFS" | cut -c1-64)
    veritysetup format "$ROOTFS_SQFS" "$ROOTFS_VERITY" \
        --salt="$salt" --uuid="$(fmt_uuid "${salt:32:32}")" > "$WORKDIR/rootfs-verity-info.txt"
    awk '/Root hash:/ {print $3}' "$WORKDIR/rootfs-verity-info.txt" | tr -d '\n' > "$ROOTFS_ROOTHASH"
    local rh; rh=$(cat "$ROOTFS_ROOTHASH")
    [[ "$rh" =~ ^[0-9a-f]{64}$ ]] || die "could not read a sha256 root hash from veritysetup"

    # 3. GPT disk: systemd finds both partitions by UUIDs taken from roothash=.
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

    # 4. Self-check: the partitions hold the files and the hash tree verifies.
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

# Evidence collector: COLLECTOR_SRC, next to the scripts, ../verifier/, or $SVSM_TEST/svsm-check/.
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

# One hash over all root-tree inputs besides the base image; rootfs.img is reused only if it is unchanged.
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

# Every library the agent links must be in the measured root, not only in the sysext (else exit 127 before the merge).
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

# Install agent, verifier configuration, evidence loop, sysext merge and KBS client under /usr, enabled at boot.
install_attestation() {
    local tree="$1" ov="$WORKDIR/vendor-overlay" collector
    collector=$(find_collector)
    check_agent_libs "$tree"
    # openssl must be in the measured root: kbs-get-key.sh needs it to unwrap the key that unlocks the sysext.
    [[ -x "$tree/usr/bin/openssl" ]] \
        || die "no /usr/bin/openssl in the root tree: kbs-get-key.sh needs it (add the openssl package to BASE_PKGS in provision-sysext.sh)"
    rm -rf "$ov"
    mkdir -p "$ov/usr/bin" "$ov/usr/lib/keylime" "$ov/usr/lib/svsm" \
             "$ov/usr/lib/systemd/system/multi-user.target.wants"
    install -m 0755 "$KEYLIME_AGENT_BIN" "$ov/usr/bin/keylime_push_model_agent"
    install -m 0644 "$KEYLIME_CA_CERT"   "$ov/usr/lib/keylime/cacert.crt"
    install -m 0755 "$collector"         "$ov/usr/lib/svsm/collect-svsm-evidence.sh"

    # Option names from rust-keylime v0.2.10; run_as = "" keeps the agent root (no keylime user in the image).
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

    # Agent unit: starts only after svsm-verifier-config has written the verifier settings from the add-on.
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

    # Verifier settings from the measured command line (svsm.verifier_url=, svsm.registrar=, svsm.evidence_url=); no fallback.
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

    # Evidence loop: answer the verifier's nonce at svsm.evidence_url= with an SVSM report.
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

    # Sysext merge pinned by the measured command line (svsm.sysext_roothash=, svsm.kbs_url=); no fallback.
    # veritysetup open exits 0 even for a wrong root hash, so the script checks the status line (E26).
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
    # oneshot without a start timeout, so it can wait for the KBS; the agent's enrollment is not blocked by it.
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

    # 1. Copy all files out of the base image (numeric owners, modes, xattrs; no ACLs: squashfs can't store them).
    local tree="$WORKDIR/rootfs-tree" tarball="$WORKDIR/rootfs.tar"
    sudo rm -rf "$tree" "$tarball"
    mkdir -p "$tree"
    echo "Extracting the root tree from $(basename "$BASE_OS_IMG") ..."
    sudo guestfish --ro -a "$BASE_OS_IMG" -i tar-out / "$tarball" numericowner:true xattrs:true
    sudo tar -C "$tree" --numeric-owner --xattrs --xattrs-include='*' -xpf "$tarball"
    sudo rm -f "$tarball"

    # 2. Read-only image: empty /boot and fstab, empty machine-id (so PCR 15 differs per boot), no build-time state.
    sudo find "$tree/boot" -mindepth 1 -delete
    # The marker text below is part of the root hash: keep it byte-identical.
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
    # Rebuild when missing, when the base image is newer, or when the command line changed.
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
