# bench/ — E27: boot time and attestation time

Nothing here changes a measured file: the vendor UKI, the root filesystem, the add-on and
`esp-verity.img` stay as they are, so PCR 4 / 12 and the policies stay valid.

| File | Role |
| --- | --- |
| `bootlog.py` | runs a launcher in a pseudo-terminal; timestamps every console and debug-port line; optional auto-login, guest block (systemd's own timestamps), Ctrl-A x |
| `qemu-stamp.sh` + `qemu-stamp.conf` | stand-in for `$QEMU`: prints `@@QEMU_EXEC <epoch>`, points `-debugcon` at bootlog's FIFO, execs the real QEMU (`REAL=` in the conf) |
| `launch-vm-nosvsm.sh` | the same guest as plain SEV-SNP without the SVSM (`-bios OVMF_FD`, VMPL0, no vTPM). Baseline only |
| `make-nosvsm-esp.sh` | `esp-nosvsm.img` = copy of `esp-verity.img` + `zz-tpm2wait0.addon.efi` (`systemd.tpm2_wait=0`) |
| `attest-auto.sh` | starts `gate-enroll.sh` the moment the agent's registrar row is active; logs epochs |
| `run-series.sh svsm\|nosvsm N` | N boots in a row (deletes the old agent first for `svsm`) |
| `analyse.py DIR` | `phases.csv` (one row per boot) and `summary.md` (median/min/max, svsm − nosvsm) |

Time zero of a boot = QEMU exec. All times are the host's wall clock, the same clock the gate's
`runs/` and the KBS's `kbs-runs/` folders use.
