# shellcheck shell=bash
# shellcheck disable=SC2034  # this file only defines variables for the scripts that source it
# =============================================================================
# common.sh -- shared configuration and helpers. SOURCED by:
#   build-image.sh      (OS vendor role)
#   provision-sysext.sh, build-sysext.sh, assemble-esp.sh   (developer role)
#   launch-vm.sh        (platform operator role)
# Not meant to be run on its own.
#
# Where things live (nothing is hard-coded to one machine):
#   SCRIPT_DIR   the folder this file is in; found from BASH_SOURCE, so the
#                scripts work from any current directory and after a git clone.
#   SVSM_TEST    the folder with the third-party checkouts and builds
#                (svsm-v71/, rust-keylime/, keylime-state/, ...). Found by
#                walking up from SCRIPT_DIR until a folder containing
#                svsm-v71/ or svsm-guest/ turns up (flat layout on the host:
#                scripts directly in ~/svsm_test; repo layout: ~/svsm_test/
#                <repo>/scripts). If nothing is found: the folder above
#                scripts/ (a fresh clone), or SCRIPT_DIR itself.
#   WORKDIR      everything the scripts create. Default $SVSM_TEST/svsm-guest.
#   local.env    optional, next to this file, NOT committed: machine-specific
#                overrides (QEMU=..., IGVM=..., IGVM_LIBDIR=..., SVSM_TEST=...).
# Every variable can also be set in the environment for one run.
# =============================================================================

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

# The extensions disk is a LUKS2 container (confidentiality) around an ext4 that holds the sysext
# (squashfs + dm-verity hash tree + root hash). LUKS_KEY is the developer's LOCAL TEST key: not secret
# (the host that holds the disk also serves the key), it only proves the mechanism; the real key comes
# from the KBS after attestation. Own folder: only this folder is ever served to the guest
# (python3 -m http.server --directory), never WORKDIR itself (it holds all the images).
KEYSERVE_DIR="$WORKDIR/keyserve"
LUKS_KEY="${LUKS_KEY:-$KEYSERVE_DIR/test-luks.key}"
LUKS_MAP="svsm-ext-build"        # device-mapper name while a build has the container open

# Root filesystem: verity (read-only squashfs + dm-verity, default) or rw (writable base-os.img)
ROOTFS_MODE="${ROOTFS_MODE:-verity}"
ROOTFS_SQFS="$WORKDIR/rootfs.squashfs"        # data: the filesystem itself
ROOTFS_VERITY="$WORKDIR/rootfs.verity"        # hash tree (Merkle tree) over the data
ROOTFS_ROOTHASH="$WORKDIR/rootfs.roothash"    # 32-byte root of that tree, as hex
ROOTFS_IMG="${ROOTFS_IMG:-$WORKDIR/rootfs.img}"   # GPT disk the guest boots from (data + hash partitions)

# UKI + ESP names depend on the mode (the vendor builds the UKI, the developer
# assembles the ESP, the operator launches it: all three need the same names).
# verity mode: build-image.sh appends roothash=<hex> to UKI_CMDLINE; nothing on
# this line depends on the platform (no device names), so one UKI value is
# valid on any host. systemd.tpm2_wait=1: make tpm2.target wait for the TPM
# device, so the measured-UKI units do not run before tpm_svsm has loaded.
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

# 32 hex digits -> 8-4-4-4-12 UUID text. systemd-veritysetup-generator copies
# the raw first / last 16 bytes of the root hash and prints them this way
# (veritysetup-generator.c, determine_device), so no UUID version bits.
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
