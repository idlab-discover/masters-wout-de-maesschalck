# bench/: E28, boot time and attestation time

Measures what SEV-SNP and the SVSM add to the boot, and how long the attestation chain takes, by booting the same
guest as an ordinary VM (`plain`), as a SEV-SNP guest without SVSM (`nosvsm`) and as the attested SEV-SNP + SVSM
guest (`svsm`). Nothing here changes a measured file. Time zero of a boot is QEMU's exec; all times are the host's
wall clock, the same clock the gate's and the KBS's run folders use.

| File | Role |
| --- | --- |
| `run-ab.sh` | rounds of `plain`, `nosvsm`, `svsm` per firmware variant (`VARIANTS`, `ROUNDS`, `ATTEST`, `OUT`); produced the thesis data |
| `run-series.sh svsm\|nosvsm\|plain N` | N boots of one configuration in a row (the earlier series) |
| `bootlog.py` | runs a launcher in a pseudo-terminal, timestamps every console and debug-port line, logs in, collects systemd's own timestamps, quits QEMU |
| `qemu-stamp.sh` + `qemu-stamp.conf` | stand-in for QEMU: prints `@@QEMU_EXEC <epoch>` and execs the real QEMU (**set `REAL=` in the conf to your QEMU**) |
| `launch-vm-nosvsm.sh`, `launch-vm-plain.sh` | the baselines (need `OVMF_FD=` the OVMF that is inside the IGVM) |
| `make-nosvsm-esp.sh` | ESP for the baselines (`esp-verity.img` + an add-on with `systemd.tpm2_wait=0`); regenerate after every vendor rebuild |
| `attest-auto.sh` | starts `gate-enroll.sh` the moment the agent is registered |
| `analyse.py FOLDER --skip-first` | `phases.csv`, `stats.csv`, `comparison.csv`, `summary.md` |
| `restore-mtimes.py` | puts back the file times in `data/e28/` after a checkout (`data/README.md`) |
| `e28_graphs.ipynb` | the thesis figures and LaTeX tables from a `phases.csv` |

The thesis series (release firmware, 30 boots per configuration, attestation on):

```bash
sudo true                                    # the harness runs QEMU through sudo
cd ~/svsm_test/bench && NOSVSM_ESP=$HOME/svsm_test/release-fw/esp-nosvsm-current.img ./make-nosvsm-esp.sh
VARIANTS=release ROUNDS=31 ATTEST=1 OUT=$HOME/svsm_test/logs/e28-n30-release-4g ./run-ab.sh
python3 analyse.py ~/svsm_test/logs/e28-n30-release-4g/release --skip-first
```

With `ATTEST=1` the Keylime verifier, the registrar and the KBS must run, `svsm-attestd.py` must be stopped, and the
launch measurement of the release IGVM must be in `svsm-check/reference.json` for the duration of the series.
