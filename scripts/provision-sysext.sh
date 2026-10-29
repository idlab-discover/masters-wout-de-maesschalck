#!/bin/bash
# =============================================================================
# provision-sysext.sh -- fetch and stage everything the SVSM guest needs,
# ahead of time and on the host, so building the guest image needs no
# network and no apt inside the image.
#
# Produces (in ~/svsm_test/svsm-guest/):
#   debs/base/      .debs that script-svsm.sh installs offline into the base
#                   image (only what systemd itself needs for TPM2 support:
#                   libtss2-rc + whatever it depends on that the image lacks)
#   debs/sysext/    .debs for the sysext (tpm2-tools + its missing libraries)
#   sysext-root/    the sysext tree: extracted .debs + snpguest + hello-ext +
#                   Keylime push agent (if built) + extension-release +
#                   MANIFEST (versions and sha256 sums)
#
# Dependency resolution uses the cloud image's own /var/lib/dpkg/status, so
# only packages the image does not already have are fetched. apt runs on the
# host as the normal user with a private state directory; the host's apt
# configuration is not touched.
#
# Usage:
#   ~/svsm_test/provision-sysext.sh                 # fetch + build sysext-root
#   SYSEXT_PKGS="tpm2-tools jq" ~/svsm_test/provision-sysext.sh
#   SNPGUEST_BIN=/path/to/snpguest ~/svsm_test/provision-sysext.sh
#   KEYLIME_AGENT_BIN= ~/svsm_test/provision-sysext.sh   # build without the agent
# Then: rm the old outputs and run script-svsm.sh (see its header).
# =============================================================================
set -euo pipefail

# ------------------------------------------------------------------ config ---
SVSM_TEST="${SVSM_TEST:-$HOME/svsm_test}"
WORKDIR="${WORKDIR:-$SVSM_TEST/svsm-guest}"

UBUNTU_RELEASE="${UBUNTU_RELEASE:-resolute}"      # 26.04 LTS
UBUNTU_VERSION_ID="${UBUNTU_VERSION_ID:-26.04}"
CLOUD_IMG_URL="${CLOUD_IMG_URL:-https://cloud-images.ubuntu.com/releases/${UBUNTU_RELEASE}/release/ubuntu-${UBUNTU_VERSION_ID}-server-cloudimg-amd64.img}"
CLOUD_IMG="$WORKDIR/ubuntu-${UBUNTU_VERSION_ID}-cloudimg.qcow2"
MIRROR="${MIRROR:-http://archive.ubuntu.com/ubuntu}"
SECURITY_MIRROR="${SECURITY_MIRROR:-http://security.ubuntu.com/ubuntu}"
KEYRING="${KEYRING:-/usr/share/keyrings/ubuntu-archive-keyring.gpg}"

# Installed into the base image (offline dpkg -i). Keep this minimal: only
# what systemd needs at boot (pcrextend, pcrphase, has-tpm2 "libraries").
BASE_PKGS="${BASE_PKGS:-libtss2-rc0t64}"
# Shipped in the sysext (extracted, /usr only).
SYSEXT_PKGS="${SYSEXT_PKGS:-tpm2-tools}"

# snpguest: built from crates.io with the host's cargo unless a binary is given
SNPGUEST_VERSION="${SNPGUEST_VERSION:-0.10.0}"
SNPGUEST_BIN="${SNPGUEST_BIN:-}"

# Keylime push-model agent, built on the host beforehand
# (cargo build --release --bin keylime_push_model_agent in rust-keylime v0.2.10).
# If the binary is missing, the sysext is built without the agent.
KEYLIME_AGENT_BIN="${KEYLIME_AGENT_BIN-$SVSM_TEST/rust-keylime/target/release/keylime_push_model_agent}"
# The verifier's CA certificate: created on the verifier's first start.
KEYLIME_CA_CERT="${KEYLIME_CA_CERT:-$SVSM_TEST/keylime-state/cv_ca/cacert.crt}"
# Name the guest uses for the verifier. Must be in the verifier certificate's
# subjectAltName (Keylime puts the host's hostname there).
KEYLIME_VERIFIER_NAME="${KEYLIME_VERIFIER_NAME:-$(hostname)}"
# Where the guest reaches the host: QEMU user networking (slirp) maps
# 10.0.2.2 to the host's 127.0.0.1.
KEYLIME_HOST_IP="${KEYLIME_HOST_IP:-10.0.2.2}"
# Fixed agent UUID. This is Keylime's default UUID, which keylime_tenant also
# uses when no -u is given.
KEYLIME_AGENT_UUID="${KEYLIME_AGENT_UUID:-d432fbb3-d2f1-4a97-9ef7-75bd81c00000}"

EXT_NAME="${EXT_NAME:-myext}"

APT_ROOT="$WORKDIR/apt-root"
DEB_BASE="$WORKDIR/debs/base"
DEB_SYSEXT="$WORKDIR/debs/sysext"
SYSEXT_ROOT="$WORKDIR/sysext-root"

# ----------------------------------------------------------------- helpers ---
log()  { echo -e "\n\033[1;34m==> $*\033[0m"; }
warn() { echo -e "\033[1;33mWARNING: $*\033[0m" >&2; }
die()  { echo -e "\033[1;31mERROR: $*\033[0m" >&2; exit 1; }

check_tools() {
    local missing=()
    for t in "$@"; do command -v "$t" >/dev/null 2>&1 || missing+=("$t"); done
    ((${#missing[@]} == 0)) || die "missing host tools: ${missing[*]}"
}

APT_OPTS=()
apt_setup() {
    log "[1/4] Private apt state for Ubuntu $UBUNTU_RELEASE (based on the cloud image's dpkg status)"
    if [[ ! -f "$CLOUD_IMG" ]]; then
        echo "Downloading $CLOUD_IMG_URL"
        wget -q --show-progress -O "$CLOUD_IMG.part" "$CLOUD_IMG_URL"
        mv "$CLOUD_IMG.part" "$CLOUD_IMG"
    fi
    [[ -f "$KEYRING" ]] || die "archive keyring not found: $KEYRING (package ubuntu-keyring)"

    rm -rf "$APT_ROOT"
    mkdir -p "$APT_ROOT"/etc/apt/{sources.list.d,preferences.d,apt.conf.d,trusted.gpg.d} \
             "$APT_ROOT"/var/lib/apt/lists/partial \
             "$APT_ROOT"/var/cache/apt/archives/partial \
             "$APT_ROOT"/var/lib/dpkg
    cp "$KEYRING" "$APT_ROOT/archive-keyring.gpg"

    # What the guest image already has installed
    # shellcheck disable=SC2024  # the redirect is meant to run as the normal user
    sudo virt-cat -a "$CLOUD_IMG" /var/lib/dpkg/status > "$APT_ROOT/var/lib/dpkg/status"
    echo "Cloud image has $(grep -c '^Package:' "$APT_ROOT/var/lib/dpkg/status") packages installed"

    local k="signed-by=$APT_ROOT/archive-keyring.gpg"
    cat > "$APT_ROOT/etc/apt/sources.list" <<EOF
deb [arch=amd64 $k] $MIRROR $UBUNTU_RELEASE main universe
deb [arch=amd64 $k] $MIRROR $UBUNTU_RELEASE-updates main universe
deb [arch=amd64 $k] $SECURITY_MIRROR $UBUNTU_RELEASE-security main universe
EOF

    APT_OPTS=(
        -o "Dir=$APT_ROOT"
        -o "Dir::State::status=$APT_ROOT/var/lib/dpkg/status"
        -o "Dir::Etc::SourceList=$APT_ROOT/etc/apt/sources.list"
        -o "Dir::Etc::SourceParts=$APT_ROOT/etc/apt/sources.list.d"
        -o "Dir::Etc::Parts=$APT_ROOT/etc/apt/apt.conf.d"
        -o "Dir::Etc::Preferences=$APT_ROOT/etc/apt/preferences"
        -o "Dir::Etc::PreferencesParts=$APT_ROOT/etc/apt/preferences.d"
        -o "Dir::Etc::TrustedParts=$APT_ROOT/etc/apt/trusted.gpg.d"
        -o "Dir::Cache=$APT_ROOT/var/cache/apt"
        -o "Dir::State=$APT_ROOT/var/lib/apt"
        -o "APT::Architecture=amd64"
        -o "APT::Architectures::=amd64"
        -o "Acquire::Languages=none"
        -o "APT::Install-Recommends=false"
        -o "Debug::NoLocking=1"
    )
    apt-get "${APT_OPTS[@]}" update
}

# download_closure <outdir> <pkgs...>: all .debs needed to install pkgs on
# top of the image's current status (dependencies already present are skipped)
download_closure() {
    local out="$1"; shift
    rm -rf "$out"; mkdir -p "$out/partial"
    apt-get "${APT_OPTS[@]}" -o "Dir::Cache::archives=$out" \
        --download-only -y install "$@" >/dev/null
    rm -rf "$out/partial" "$out/lock"
}

fetch_debs() {
    log "[2/4] Downloading .debs: base = $BASE_PKGS ; sysext = $SYSEXT_PKGS"
    # base set: what BASE_PKGS need on top of the image
    # sysext set: what (BASE_PKGS + SYSEXT_PKGS) need, minus the base set
    local both="$WORKDIR/debs/.both"
    # shellcheck disable=SC2086  # package lists are word-split on purpose
    download_closure "$DEB_BASE" $BASE_PKGS
    # shellcheck disable=SC2086
    download_closure "$both" $BASE_PKGS $SYSEXT_PKGS
    rm -rf "$DEB_SYSEXT"; mkdir -p "$DEB_SYSEXT"
    local f
    for f in "$both"/*.deb; do
        [[ -e "$DEB_BASE/$(basename "$f")" ]] || mv "$f" "$DEB_SYSEXT/"
    done
    rm -rf "$both"
    echo "base:";   ls -1 "$DEB_BASE"   | sed 's/^/  /'
    echo "sysext:"; ls -1 "$DEB_SYSEXT" | sed 's/^/  /'
    ls "$DEB_BASE"/*.deb >/dev/null 2>&1 \
        || warn "base set is empty: the image already has $BASE_PKGS"
}

get_snpguest() {
    log "[3/4] snpguest"
    local dst="$WORKDIR/snpguest"
    if [[ -n "$SNPGUEST_BIN" ]]; then
        [[ -x "$SNPGUEST_BIN" ]] || die "SNPGUEST_BIN=$SNPGUEST_BIN is not executable"
        cp "$SNPGUEST_BIN" "$dst"
        echo "Using provided binary $SNPGUEST_BIN"
    elif [[ -x "$dst" && "$("$dst" --version 2>/dev/null)" == *"$SNPGUEST_VERSION"* ]]; then
        echo "Using cached $dst ($("$dst" --version))"
    else
        check_tools cargo
        echo "Building snpguest $SNPGUEST_VERSION from crates.io (needs pkg-config + libssl-dev on the host if it links OpenSSL)"
        local root="$WORKDIR/snpguest-build"
        cargo install --locked --root "$root" --version "$SNPGUEST_VERSION" snpguest
        cp "$root/bin/snpguest" "$dst"
    fi
    echo "Shared libraries snpguest needs (must exist in the guest):"
    ldd "$dst" | sed 's/^/  /' || true
}

# add_keylime_agent: binary + config + verifier CA + systemd unit, all under
# /usr (a sysext cannot carry /etc). The agent is pointed at its config with
# KEYLIME_AGENT_CONFIG in the unit.
add_keylime_agent() {
    if [[ -z "$KEYLIME_AGENT_BIN" || ! -x "$KEYLIME_AGENT_BIN" ]]; then
        warn "no Keylime agent at '$KEYLIME_AGENT_BIN': sysext built without it"
        return
    fi
    [[ -f "$KEYLIME_CA_CERT" ]] \
        || die "Keylime agent found, but no verifier CA at $KEYLIME_CA_CERT (start keylime_verifier once first)"

    echo "Adding Keylime push agent ($KEYLIME_AGENT_BIN)"
    install -m 0755 "$KEYLIME_AGENT_BIN" "$SYSEXT_ROOT/usr/bin/keylime_push_model_agent"
    install -d "$SYSEXT_ROOT/usr/lib/keylime" "$SYSEXT_ROOT/usr/lib/systemd/system"
    install -m 0644 "$KEYLIME_CA_CERT" "$SYSEXT_ROOT/usr/lib/keylime/cacert.crt"

    # Option names checked in rust-keylime v0.2.10 (keylime/src/config/base.rs).
    # run_as = "": the agent runs as root (default "keylime:tss" needs that
    # user and group in the image).
    cat > "$SYSEXT_ROOT/usr/lib/keylime/agent.conf" <<EOF
[agent]
uuid = "$KEYLIME_AGENT_UUID"
verifier_url = "https://$KEYLIME_VERIFIER_NAME:8881"
verifier_tls_ca_cert = "/usr/lib/keylime/cacert.crt"
registrar_ip = "$KEYLIME_HOST_IP"
registrar_port = 8890
attestation_interval_seconds = 30
keylime_dir = "/var/lib/keylime"
run_as = ""
tpm_hash_alg = "sha256"
tpm_encryption_alg = "rsa"
tpm_signing_alg = "rsassa"
EOF

    # Unit based on rust-keylime's dist/systemd/system/keylime_push_model_agent.service.
    # ExecStartPre: the verifier's TLS name must resolve to the slirp host
    # address; /etc/hosts lives on the (writable) root fs, not in the sysext.
    # ("\$\$" becomes "$$" in the file: systemd's escape for a literal "$".)
    cat > "$SYSEXT_ROOT/usr/lib/systemd/system/keylime-push-agent.service" <<EOF
[Unit]
Description=Keylime push-model agent (thesis test)
After=network-online.target
Wants=network-online.target
ConditionPathExists=/dev/tpmrm0
Conflicts=keylime_agent.service

[Service]
Environment=KEYLIME_AGENT_CONFIG=/usr/lib/keylime/agent.conf
Environment=TCTI=device:/dev/tpmrm0
Environment=RUST_LOG=keylime_push_model_agent=info,keylime=info
StateDirectory=keylime
ExecStartPre=/bin/sh -c 'grep -q " $KEYLIME_VERIFIER_NAME\$\$" /etc/hosts || echo "$KEYLIME_HOST_IP $KEYLIME_VERIFIER_NAME" >> /etc/hosts'
ExecStart=/usr/bin/keylime_push_model_agent
Restart=on-failure
RestartSec=30s
EOF

    echo "Shared libraries the agent needs (must exist in the guest):"
    ldd "$KEYLIME_AGENT_BIN" | sed 's/^/  /' || true
}

build_tree() {
    log "[4/4] Assembling $SYSEXT_ROOT"
    rm -rf "$SYSEXT_ROOT"
    mkdir -p "$SYSEXT_ROOT/usr/bin" "$SYSEXT_ROOT/usr/lib/extension-release.d" \
             "$SYSEXT_ROOT/usr/lib/svsm-sysext"

    local deb dropped=()
    for deb in "$DEB_SYSEXT"/*.deb; do
        [[ -e "$deb" ]] || continue
        dpkg-deb -x "$deb" "$SYSEXT_ROOT"
    done
    # A sysext can only carry /usr (and /opt). Drop the rest, but report it.
    local d f
    for d in "$SYSEXT_ROOT"/*; do
        case "$(basename "$d")" in
            usr|opt) ;;
            *)
                while IFS= read -r f; do dropped+=("$f"); done \
                    < <(cd "$SYSEXT_ROOT" && find "$(basename "$d")" \( -type f -o -type l \))
                rm -rf "$d" ;;
        esac
    done
    if ((${#dropped[@]})); then
        warn "dropped files outside /usr (a sysext cannot ship them; use a confext if needed):"
        printf '  %s\n' "${dropped[@]}" >&2
    fi
    # Docs and man pages are not needed in the guest
    rm -rf "$SYSEXT_ROOT"/usr/share/{doc,man,lintian,bash-completion}

    install -m 0755 "$WORKDIR/snpguest" "$SYSEXT_ROOT/usr/bin/snpguest"
    printf '#!/bin/bash\necho "Confidential extension loaded"\n' > "$SYSEXT_ROOT/usr/bin/hello-ext"
    chmod +x "$SYSEXT_ROOT/usr/bin/hello-ext"
    add_keylime_agent

    # Must match the guest's os-release, or systemd-sysext refuses it
    cat > "$SYSEXT_ROOT/usr/lib/extension-release.d/extension-release.$EXT_NAME" <<EOF
ID=ubuntu
VERSION_ID="$UBUNTU_VERSION_ID"
EOF

    # MANIFEST: what is in this sysext, for reproducibility / attestation notes
    {
        echo "# sysext '$EXT_NAME' built by provision-sysext.sh on $(date -Iseconds)"
        echo "# target: Ubuntu $UBUNTU_VERSION_ID ($UBUNTU_RELEASE), cloud image $(basename "$CLOUD_IMG")"
        echo "[packages]"
        for deb in "$DEB_SYSEXT"/*.deb; do
            [[ -e "$deb" ]] || continue
            echo "$(dpkg-deb -f "$deb" Package) $(dpkg-deb -f "$deb" Version) sha256:$(sha256sum "$deb" | cut -d' ' -f1)"
        done
        echo "[base-image packages (installed by script-svsm.sh, not in this sysext)]"
        for deb in "$DEB_BASE"/*.deb; do
            [[ -e "$deb" ]] || continue
            echo "$(dpkg-deb -f "$deb" Package) $(dpkg-deb -f "$deb" Version) sha256:$(sha256sum "$deb" | cut -d' ' -f1)"
        done
        echo "[binaries]"
        echo "snpguest $("$WORKDIR/snpguest" --version 2>/dev/null | awk '{print $NF}') sha256:$(sha256sum "$WORKDIR/snpguest" | cut -d' ' -f1)"
        if [[ -f "$SYSEXT_ROOT/usr/bin/keylime_push_model_agent" ]]; then
            local src
            src="$(dirname "$(dirname "$(dirname "$KEYLIME_AGENT_BIN")")")"
            echo "keylime_push_model_agent $(git -C "$src" describe --tags 2>/dev/null || echo unknown) sha256:$(sha256sum "$SYSEXT_ROOT/usr/bin/keylime_push_model_agent" | cut -d' ' -f1)"
            echo "keylime verifier CA sha256:$(sha256sum "$SYSEXT_ROOT/usr/lib/keylime/cacert.crt" | cut -d' ' -f1)"
        fi
    } > "$SYSEXT_ROOT/usr/lib/svsm-sysext/MANIFEST"

    echo "sysext tree: $(find "$SYSEXT_ROOT" -type f | wc -l) files, $(du -sh "$SYSEXT_ROOT" | cut -f1)"
    echo "Binaries: $(ls "$SYSEXT_ROOT/usr/bin" | tr '\n' ' ')"
    echo "MANIFEST:"; sed 's/^/  /' "$SYSEXT_ROOT/usr/lib/svsm-sysext/MANIFEST"
}

# -------------------------------------------------------------------- main ---
[[ -d "$SVSM_TEST" ]] || die "$SVSM_TEST does not exist (set SVSM_TEST=...)"
mkdir -p "$WORKDIR"
cd "$WORKDIR"
check_tools apt-get dpkg-deb virt-cat wget sha256sum ldd
apt_setup
fetch_debs
get_snpguest
build_tree
echo
echo "Done. Next: rm '$WORKDIR'/{base-os.img,uki.efi,myext.raw,extensions.img} and run $SVSM_TEST/script-svsm.sh"
