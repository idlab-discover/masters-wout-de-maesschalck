#!/bin/bash
# provision-sysext.sh: developer role (called by build-sysext.sh). Fetches on the host, ahead of time, the .debs
# the vendor image needs at boot (debs/base/) and those for the sysext (debs/sysext/), and assembles sysext-root/
# (tpm2-tools, snpguest, fraudscore + model, extension-release, MANIFEST). Image builds then need no network.
# Usage: provision-sysext.sh        Settings: SYSEXT_PKGS, SNPGUEST_BIN, FRAUD_DIR (empty = no workload)
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
. "$SCRIPT_DIR/common.sh"

# ------------------------------------------------------------------ config ---
MIRROR="${MIRROR:-http://archive.ubuntu.com/ubuntu}"
SECURITY_MIRROR="${SECURITY_MIRROR:-http://security.ubuntu.com/ubuntu}"
KEYRING="${KEYRING:-/usr/share/keyrings/ubuntu-archive-keyring.gpg}"

# Base set: what systemd needs for TPM2 at boot plus every library the agent links (checked by build-image.sh).
BASE_PKGS="${BASE_PKGS:-libtss2-rc0t64 libtss2-tctildr0t64}"
# Shipped in the sysext (extracted, /usr only).
SYSEXT_PKGS="${SYSEXT_PKGS:-tpm2-tools}"

# snpguest: built from crates.io with the host's cargo unless a binary is given
SNPGUEST_VERSION="${SNPGUEST_VERSION:-0.10.0}"
SNPGUEST_BIN="${SNPGUEST_BIN:-}"

# The developer's workload: fraudscore.py (stdlib Python) and its confidential weights, model.json.
FRAUD_DIR="${FRAUD_DIR-$SVSM_TEST/fraud}"

APT_ROOT="$WORKDIR/apt-root"
DEB_SYSEXT="$WORKDIR/debs/sysext"

# ----------------------------------------------------------------- stages ---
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

# download_closure <outdir> <pkgs...>: all .debs needed on top of the image's own dpkg status.
download_closure() {
    local out="$1"; shift
    rm -rf "$out"; mkdir -p "$out/partial"
    apt-get "${APT_OPTS[@]}" -o "Dir::Cache::archives=$out" \
        --download-only -y install "$@" >/dev/null
    rm -rf "$out/partial" "$out/lock"
}

fetch_debs() {
    log "[2/4] Downloading .debs: base = $BASE_PKGS ; sysext = $SYSEXT_PKGS"
    # Base set, then the sysext set minus the base set.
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
    if [[ -n "$FRAUD_DIR" ]]; then
        [[ -f "$FRAUD_DIR/fraudscore.py" && -f "$FRAUD_DIR/model.json" ]] \
            || die "FRAUD_DIR=$FRAUD_DIR lacks fraudscore.py or model.json (FRAUD_DIR= to build without it)"
        install -m 0755 "$FRAUD_DIR/fraudscore.py" "$SYSEXT_ROOT/usr/bin/fraudscore"
        install -D -m 0644 "$FRAUD_DIR/model.json" "$SYSEXT_ROOT/usr/share/fraudscore/model.json"
    fi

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
        echo "[base-image packages (installed by build-image.sh, not in this sysext)]"
        for deb in "$DEB_BASE"/*.deb; do
            [[ -e "$deb" ]] || continue
            echo "$(dpkg-deb -f "$deb" Package) $(dpkg-deb -f "$deb" Version) sha256:$(sha256sum "$deb" | cut -d' ' -f1)"
        done
        echo "[binaries]"
        echo "snpguest $("$WORKDIR/snpguest" --version 2>/dev/null | awk '{print $NF}') sha256:$(sha256sum "$WORKDIR/snpguest" | cut -d' ' -f1)"
        if [[ -f "$SYSEXT_ROOT/usr/bin/fraudscore" ]]; then
            echo "fraudscore sha256:$(sha256sum "$SYSEXT_ROOT/usr/bin/fraudscore" | cut -d' ' -f1)"
            echo "fraudscore-model sha256:$(sha256sum "$SYSEXT_ROOT/usr/share/fraudscore/model.json" | cut -d' ' -f1)"
        fi
    } > "$SYSEXT_ROOT/usr/lib/svsm-sysext/MANIFEST"

    echo "sysext tree: $(find "$SYSEXT_ROOT" -type f | wc -l) files, $(du -sh "$SYSEXT_ROOT" | cut -f1)"
    echo "Binaries: $(ls "$SYSEXT_ROOT/usr/bin" | tr '\n' ' ')"
    echo "MANIFEST:"; sed 's/^/  /' "$SYSEXT_ROOT/usr/lib/svsm-sysext/MANIFEST"
}

# -------------------------------------------------------------------- main ---
enter_workdir
check_tools apt-get dpkg-deb virt-cat wget sha256sum ldd
apt_setup
fetch_debs
get_snpguest
build_tree
echo
echo "Done. sysext-only change: run '$SCRIPT_DIR/build-sysext.sh pack' (UKI, rootfs and PCR 4 stay the same)."
echo "BASE_PKGS changed: also rm '$WORKDIR/base-os.img' and run build-image.sh (new initrd = new UKI = new PCR 4)."
