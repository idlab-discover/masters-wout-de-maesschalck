# Data behind the performance numbers (E28)

All boots ran on `cc-education1` (AMD EPYC 9135, 16 cores, SEV-SNP; spec in `host-spec-2026-12-03.log`), 4 vCPUs, 4 GiB
unless the folder name says 8g. Three configurations per series: `plain` (ordinary KVM VM), `nosvsm`
(SEV-SNP guest without SVSM, VMPL0, no vTPM) and `svsm` (SEV-SNP + COCONUT-SVSM + vTPM, OVMF at VMPL2,
full attestation chain). Boot 01 of every configuration is a warm-up and is dropped (`--skip-first`).

| Folder | What | Used for |
| --- | --- | --- |
| `e28/e28-n30-release-4g/release/` | 1 + 30 boots per configuration, interleaved, release OVMF, final image (vendor root `c1ed77d7…`, PCR 4 + 12 policy), attestation on for `svsm` (2026-12-09) | **all boot and attestation numbers in the thesis** |
| `e28/e28-fw-2026-12-09/{debug,release}/` | debug vs release OVMF on the same image, 1 + 4 boots per cell, timing only | the debug-logging bias |
| `e28/earlier/` | result tables only (`phases.csv`, `stats.csv`, `comparison.csv`, `summary.md`, `series.log`) of the older series: first run and tuned intervals (2026-11-21), 8 GiB, debug-firmware n = 30 at 4 and 8 GiB | history; superseded by the release series |
| `e28/gate-runs/` | the gate's folder per `svsm` boot of the release series (nonce, evidence, check result, gate log) | gate timings |
| `e28/kbs-runs/` | the KBS's folder per key request in the time windows of both raw series (request, SVSM check, Keylime status, decision; the released key itself is never stored) | KBS timings |
| `e28/mtimes.json` | nanosecond modification times of every file in `gate-runs/` and `kbs-runs/` | see below |
| `firmware-build/` | build logs of the release OVMF and the release IGVM (2026-12-09) | provenance |

Per boot: `<config>-NN.console.tsv` (every serial line with its host timestamp), `.debugcon.tsv` (firmware
debug port), `.meta.json` (QEMU start time, systemd's own timestamps from the guest), and for `svsm`
`.attest.log` (registered / gate start / gate end on the host clock) and `.attest.log.gate.out`.

## Release firmware and the allow-list

The release series uses an OVMF built with
`build -a X64 -t GCC -p OvmfPkg/OvmfPkgX64.dsc -b RELEASE -D TPM2_ENABLE` (edk2 `b03a21a63e`) and packed
into an IGVM with the same SVSM tree (`FW_FILE=… cargo xbuild configs/qemu-target.json`). Its launch
measurement (`88BC7FE2…8326`) was appended to `svsm-check/reference.json` for the duration of the series and
removed afterwards; nothing else in the chain changed. The attested reference configuration of the thesis
uses the debug build (`9B132A54…AC3D`).

## Reproducing the tables

The gate and KBS steps are timed from the **modification times** of the files the gate and the KBS write,
not from explicit timers. Git does not store modification times, so restore them first:

```bash
python3 bench/restore-mtimes.py data/e28
python3 bench/analyse.py data/e28/e28-n30-release-4g/release --skip-first \
    --kbs-runs data/e28/kbs-runs --gate-runs data/e28/gate-runs
```

This rewrites `phases.csv`, `stats.csv`, `comparison.csv` and `summary.md` in that folder; `git status`
then shows no change if the result is identical (checked for all three raw folders). The files under
`data/` are stored byte-for-byte (`data/** -text` in `.gitattributes`): the CSVs have CRLF line endings
and must not be normalised.

## Privacy note

The SNP reports inside `gate-runs/` and `kbs-runs/` carry the chip ID of the test machine.
