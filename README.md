# Remote attestation of a generic OS on an AMD SEV-SNP confidential VM

Code and data of the master's thesis of Wout De Maesschalck (Ghent University, 2026): making remote
attestation of an off-the-shelf Linux guest easier by deriving every reference value offline instead of
recording it from a booted VM.

**The architecture in short.** An OS vendor ships a measured Unified Kernel Image (UKI) and a read-only
dm-verity root filesystem that already contains the attestation agent. An application developer adds a
measured UKI add-on (which verifier to use, which KBS, the root hash of the developer's software) and an
encrypted system extension (sysext) with that software. A verifier anchors the COCONUT-SVSM vTPM in the
AMD-signed SNP report, Keylime checks the vTPM quotes, and a key broker (KBS) releases the sysext's
decryption key only to a guest that is attested right now. Every reference value (launch measurement,
PCR 4, PCR 12) is computed from the build artefacts before the first boot.

## Layout

| Folder | Role | What |
| --- | --- | --- |
| `scripts/` | OS vendor | `build-image.sh`: verity root with the agent, UKI, `vendor-reference.json` |
| | application developer | `provision-sysext.sh`, `build-sysext.sh`: the encrypted sysext; `build-addon.sh`: the UKI add-on and the predicted PCR 4 / PCR 12; `assemble-esp.sh`: the boot disk |
| | platform operator | `launch-vm.sh`: boots the three disks on QEMU + COCONUT-SVSM |
| `svsm-check/` | verifier | `svsm_ek_check.py` (AMD chain, SNP report, vTPM EK binding), `gate-enroll.sh` (enrollment gate in front of Keylime), `svsm-attestd.py` (runs the gate for every new guest), `kbs.py` (key broker), `reference.json` and the PCR policies |
| `keylime-conf/`, `keylime-env.sh` | verifier | Keylime 7.14.3 configuration (push model) |
| `fraud/` | application developer | the demo workload: a toy fraud scorer (in the sysext) and a bank stand-in (host) |
| `bench/` | evaluation | the E28 timing kit (boot and attestation time), `analyse.py`, the figure notebook |
| `data/` | evaluation | the measurements behind the thesis numbers, reproducible with `bench/analyse.py` (`data/README.md`) |
| `docs/` | | `INSTALL.md` (host stack and dependencies), `RUN.md` (build, boot, attest), `measured-sha256.txt` |

## Where to start

1. `docs/INSTALL.md`: the host (an AMD EPYC with SEV-SNP enabled) and the matched kernel / QEMU / SVSM set.
2. `docs/RUN.md`: build the images, start the verifier side, boot a guest and watch it get its key.
3. `data/README.md`: regenerate the performance tables of the thesis from the raw logs.
4. Without SEV-SNP hardware: `python3 -I svsm-check/tests/test_kbs.py` (KBS release rule on synthetic AMD evidence,
   needs `cryptography`) and `python3 svsm-check/tests/test_attestd.py` (enrollment service, needs the `sqlite3` CLI).

The repository is meant to be cloned as `~/svsm_test`: the third-party checkouts (`svsm-v71/`, `rust-keylime/`,
`keylime/`, `keylime-venv/`, ...) and everything the scripts create (`svsm-guest/`, `keylime-state/`, `logs/`)
live next to the code and are ignored by git. Several verifier-side defaults use that path.

## Test-bed shortcuts (see the thesis, limitations)

All roles run on one host; the verifier uses a private CA whose certificate is baked into the vendor root;
the agent UUID is fixed, so the previous boot's registration is removed before the next one registers
(`svsm-attestd.py` does this); the LUKS key is a local test key read by the KBS from a file; the root password
of the test image is `toor`.

## Versions

The `thesis-measured` tag holds the code exactly as it produced the thesis results (`docs/measured-sha256.txt`).
Later commits only shorten comments and move the build scripts into `scripts/`; the equivalence check is described
in that file.
