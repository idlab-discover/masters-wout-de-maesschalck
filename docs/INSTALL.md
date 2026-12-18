# Installing the test bed

Everything below is what ran on the thesis host `cc-education1`. The host stack (kernel, QEMU, SVSM, OVMF) was
built once in October 2026 and frozen; this file reconstructs those steps from the setup log and pins the
versions that were used. It was **not re-run from scratch** after the thesis: treat it as a precise recipe,
not a tested script.

## 1. Hardware and host OS

| Item | Thesis host |
| --- | --- |
| CPU | AMD EPYC 9135 (Zen 5 "Turin"), SEV-SNP enabled in the BIOS |
| Memory | 501 GiB usable (the guests use 4 GiB) |
| Host OS | Ubuntu 25.04 |
| Check | `cat /sys/module/kvm_amd/parameters/sev_snp` prints `Y`; `dmesg \| grep SEV-SNP` shows the RMP table |

## 2. The matched host stack ("7.1 set")

Kernel, QEMU and COCONUT-SVSM implement two sides of interfaces that are not upstream yet, so they only work
as a set built from matching branches. Mixing generations gives errors such as `KVM plane 2 is not supported`.

| Component | Source | Version |
| --- | --- | --- |
| Host kernel | `coconut-svsm/linux`, branch `svsm-v7.1` | `7.1.0-svsm+` (built by the supervisor; the exact commit was not recorded) |
| QEMU | `coconut-svsm/qemu`, branch `svsm-v7.1` | `f6cf8ea876` (QEMU 11.0.0), installed to `~/bin/qemu-svsm-v71/` |
| IGVM library | `microsoft/igvm` | `affe163` (igvm-v0.5.0), installed to `~/igvminst/` |
| OVMF | `tianocore/edk2` | `b03a21a63e` (edk2-stable202605) |
| COCONUT-SVSM | `coconut-svsm/svsm` | `56fb999a` (= parent of `f2f612cb`; features `vtpm`, `uefivars`) |

None of the clones carried local changes (2026-12-18: `git status` clean for the tracked files; the SVSM tree compared
file by file with upstream at the same commit).

### 2.1 Packages

```bash
sudo sed -i 's/^Types: deb$/Types: deb deb-src/' /etc/apt/sources.list.d/ubuntu.sources
sudo apt update
sudo apt build-dep qemu-system-x86
sudo apt install git build-essential nasm acpica-tools uuid-dev libslirp-dev \
    qemu-utils libguestfs-tools squashfs-tools cryptsetup-bin systemd-ukify systemd-boot-efi \
    parted dosfstools fdisk binutils wget curl tmux sqlite3 \
    python3-venv python3-gpg tpm2-tools libclang-dev libssl-dev libtss2-dev pkg-config
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh      # the thesis used rustc/cargo 1.99.0
. ~/.cargo/env && cargo install cargo-c cbindgen
```

Versions on the thesis host: systemd-ukify 257.4, cryptsetup 2.7.5, squashfs-tools 4.6.1, libguestfs 1.54.1,
Python 3.13.3, gcc 14.2.

### 2.2 Build order

```bash
cd ~/svsm_test

# IGVM library
git clone https://github.com/microsoft/igvm && git -C igvm checkout affe163
(cd igvm && PREFIX=$HOME/igvminst make -f igvm_c/Makefile install)

# QEMU (svsm-v7.1 branch, with IGVM and slirp)
git clone https://github.com/coconut-svsm/qemu qemu-v71 && git -C qemu-v71 checkout f6cf8ea876
mkdir -p qemu-v71/build && cd qemu-v71/build
PKG_CONFIG_PATH="$PKG_CONFIG_PATH:$HOME/igvminst/lib/x86_64-linux-gnu/pkgconfig/" ../configure \
    --prefix=$HOME/bin/qemu-svsm-v71/ --target-list=x86_64-softmmu --enable-igvm --enable-slirp
make -j"$(nproc)" && make install            # the configure summary must say "IGVM support: YES"
cd ~/svsm_test

# OVMF with TPM2 support (debug build = the attested reference configuration of the thesis)
git clone https://github.com/tianocore/edk2 && git -C edk2 checkout b03a21a63e
cd edk2 && git submodule update --init && make -C BaseTools && . edksetup.sh
build -a X64 -t GCC -p OvmfPkg/OvmfPkgX64.dsc -b DEBUG -D TPM2_ENABLE -D DEBUG_ON_SERIAL_PORT -D DEBUG_VERBOSE
cp Build/OvmfX64/DEBUG_GCC/FV/OVMF.fd ~/svsm_test/OVMF_COCONUT.fd
cd ~/svsm_test

# COCONUT-SVSM, with OVMF packed into the IGVM file
git clone https://github.com/coconut-svsm/svsm svsm-v71 && cd svsm-v71 && git checkout f2f612cb^
git submodule update --init
FW_FILE=$HOME/svsm_test/OVMF_COCONUT.fd cargo xbuild configs/qemu-target.json
make bin/igvmmeasure
bin/igvmmeasure --check-kvm bin/coconut-qemu.igvm measure      # the launch measurement for svsm-check/reference.json
cd ~/svsm_test
```

The debug OVMF flags come from the setup log; the exact `build` line of October was not recorded. On the thesis
host the results were `OVMF_COCONUT.fd` sha256 `ad081121…`, `coconut-qemu.igvm` sha256 `ff9a6284…` and launch
measurement `9B132A54…5F21AC3D`. An OVMF built elsewhere need not be byte-identical, so **always take the launch
measurement from your own `igvmmeasure`** and put it in `svsm-check/reference.json`.

Release firmware (used for the timing series only, see `data/README.md`):

```bash
cd ~/svsm_test/edk2 && . edksetup.sh
build -a X64 -t GCC -p OvmfPkg/OvmfPkgX64.dsc -b RELEASE -D TPM2_ENABLE
mkdir -p ~/svsm_test/release-fw && cp Build/OvmfX64/RELEASE_GCC/FV/OVMF.fd ~/svsm_test/release-fw/OVMF_RELEASE.fd
```

Building the release IGVM overwrites `svsm-v71/bin/`; back that folder up first and restore it afterwards.

## 3. Keylime (verifier side, host) and the push agent (guest side, built on the host)

```bash
cd ~/svsm_test
git clone https://github.com/keylime/keylime.git && git -C keylime checkout v7.14.3
python3 -m venv --system-site-packages keylime-venv && \
. keylime-venv/bin/activate && \
python -c "import gpg; print('gpg ok')" && \
pip install -r keylime/requirements.txt && \
pip install ./keylime
deactivate

git clone https://github.com/keylime/rust-keylime.git && git -C rust-keylime checkout v0.2.10
(cd rust-keylime && cargo build --release --bin keylime_push_model_agent)
```

`python3-gpg` only works with the system Python, hence `--system-site-packages`. The configuration files are in
`keylime-conf/` (generated with `keylime.cmd.convert_config` and set to push mode); `keylime-env.sh` points Keylime
at them and at the state folder `keylime-state/`.

Start the verifier once before the first image build: it creates the CA (`keylime-state/cv_ca/cacert.crt`) that
`build-image.sh` puts into the vendor root, and its server certificate names the host (`$(hostname)`), which is
the name `build-addon.sh` puts in the verifier URL.

```bash
. ~/svsm_test/keylime-env.sh && keylime_verifier     # wait for "Listening on 127.0.0.1:8881", then Ctrl-C
```

## 4. Machine-specific settings

`svsm-check/reference.json` holds the values of the thesis host: the AMD Turin ARK fingerprint, the launch
measurement, the minimum TCB and a chip-ID allow-list (`chip_ids`). On another machine set the measurement from
`igvmmeasure`, and replace or empty `chip_ids`. Other paths (QEMU, IGVM, IGVM library) can be overridden in
`scripts/local.env`, for example:

```bash
QEMU=$HOME/bin/qemu-svsm-v71/bin/qemu-system-x86_64
IGVM=$HOME/svsm_test/svsm-v71/bin/coconut-qemu.igvm
IGVM_LIBDIR=$HOME/igvminst/lib/x86_64-linux-gnu
```
