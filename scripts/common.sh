# shellcheck shell=bash
# shellcheck disable=SC2034  # this file only defines variables for the scripts that source it
# common.sh: shared settings and helpers, sourced by the build and launch scripts (not run on its own).
# SVSM_TEST = the folder with the third-party builds (svsm-v71/, rust-keylime/, keylime-state/, ...), found by
# walking up from this file; WORKDIR = everything the scripts create (default $SVSM_TEST/svsm-guest).
# Machine-specific overrides (QEMU=, IGVM=, IGVM_LIBDIR=, SVSM_TEST=) go in local.env next to this file.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# machine-specific overrides first, so they win over the defaults below
# shellcheck source=/dev/null
[[ -f "$SCRIPT_DIR/local.env" ]] && . "$SCRIPT_DIR/local.env"

find_svsm_test() {
    local d="$SCRIPT_DIR"
    for _ in 0 1 2 3; do
        if [[ -d "$d/svsm-v71" || -d "$d/svsm-guest" ]]; then echo "$d"; return; fi
        d="$(dirname "$d")"
    done
    if [[ "$(basename "$SCRIPT_DIR")" == scripts ]]; then dirname "$SCRIPT_DIR"; else echo "$SCRIPT_DIR"; fi
}
SVSM_TEST="${SVSM_TEST:-$(find_svsm_test)}"
WORKDIR="${WORKDIR:-$SVSM_TEST/svsm-guest}"

FORCE="${FORCE:-0}"

# Guest OS
UBUNTU_RELEASE="${UBUNTU_RELEASE:-resolute}"      # 26.04 LTS
UBUNTU_VERSION_ID="${UBUNTU_VERSION_ID:-26.04}"   # must match the guest's /etc/os-release
CLOUD_IMG_URL="${CLOUD_IMG_URL:-https://cloud-images.ubuntu.com/releases/${UBUNTU_RELEASE}/release/ubuntu-${UBUNTU_VERSION_ID}-server-cloudimg-amd64.img}"
CLOUD_IMG="$WORKDIR/ubuntu-${UBUNTU_VERSION_ID}-cloudimg.qcow2"
BASE_OS_IMG="$WORKDIR/base-os.img"
EXT_NAME="${EXT_NAME:-myext}"

# Provisioned by provision-sysext.sh
DEB_BASE="${DEB_BASE:-$WORKDIR/debs/base}"
SYSEXT_ROOT="${SYSEXT_ROOT:-$WORKDIR/sysext-root}"
EXTENSIONS_IMG="$WORKDIR/extensions.img"

# Extensions disk = LUKS2 around an ext4 with the sysext; LUKS_KEY is a local TEST key, the real one comes from the KBS.
KEYSERVE_DIR="$WORKDIR/keyserve"
LUKS_KEY="${LUKS_KEY:-$KEYSERVE_DIR/test-luks.key}"
LUKS_MAP="svsm-ext-build"        # device-mapper name while a build has the container open

# Root filesystem: verity (read-only squashfs + dm-verity, default) or rw (writable base-os.img)
ROOTFS_MODE="${ROOTFS_MODE:-verity}"
ROOTFS_SQFS="$WORKDIR/rootfs.squashfs"        # data: the filesystem itself
ROOTFS_VERITY="$WORKDIR/rootfs.verity"        # hash tree (Merkle tree) over the data
ROOTFS_ROOTHASH="$WORKDIR/rootfs.roothash"    # 32-byte root of that tree, as hex
ROOTFS_IMG="${ROOTFS_IMG:-$WORKDIR/rootfs.img}"   # GPT disk the guest boots from (data + hash partitions)

# One UKI command line for every host (no device names); systemd.tpm2_wait=1 waits for the SVSM vTPM.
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

# ----------------------------------------------------------------- helpers ---
log()  { echo -e "\n\033[1;34m==> $*\033[0m"; }
warn() { echo -e "\033[1;33mWARNING: $*\033[0m" >&2; }
die()  { echo -e "\033[1;31mERROR: $*\033[0m" >&2; exit 1; }
need() { [[ "$FORCE" == 1 || ! -e "$1" ]]; }   # true if $1 must be (re)built

version_ge() { [[ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n1)" == "$2" ]]; }

# 32 hex digits -> UUID text, as systemd-veritysetup-generator derives partition UUIDs from the root hash.
fmt_uuid() { local h="${1,,}"; echo "${h:0:8}-${h:8:4}-${h:12:4}-${h:16:4}-${h:20:12}"; }

check_tools() {
    local missing=()
    for t in "$@"; do command -v "$t" >/dev/null 2>&1 || missing+=("$t"); done
    ((${#missing[@]} == 0)) || die "missing host tools: ${missing[*]}
  Ubuntu packages: qemu-utils libguestfs-tools squashfs-tools cryptsetup-bin systemd-ukify python3 parted dosfstools fdisk wget"
}

cleanup() {
    # Unmount/detach anything a failed run left behind
    for m in "$WORKDIR/mnt_ext" "$WORKDIR/mnt_esp"; do
        if mountpoint -q "$m" 2>/dev/null; then sudo umount "$m" || true; fi
        rmdir "$m" 2>/dev/null || true
    done
    if [[ -e "/dev/mapper/$LUKS_MAP" ]]; then sudo cryptsetup close "$LUKS_MAP" 2>/dev/null || true; fi
    if [[ -n "${LOOP_DEV:-}" ]]; then sudo losetup -d "$LOOP_DEV" 2>/dev/null || true; fi
}
trap cleanup EXIT

# The scripts are meant to run from any directory; they work inside WORKDIR.
enter_workdir() {
    [[ -d "$SVSM_TEST" ]] || die "$SVSM_TEST does not exist (set SVSM_TEST=... or create scripts/local.env)"
    mkdir -p "$WORKDIR"
    cd "$WORKDIR" || die "cannot enter $WORKDIR"
}
