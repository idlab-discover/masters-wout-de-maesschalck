# Build, boot and attest

Prerequisites: `docs/INSTALL.md` done, the repository at `~/svsm_test`, the verifier started once (its CA exists).
All commands run on the host. The guest has no SSH: its serial console is the QEMU window.

## 1. Build the images (developer, vendor, developer, deployer)

```bash
mkdir -p ~/svsm_test/logs
~/svsm_test/scripts/build-sysext.sh all 2>&1 | tee -a ~/svsm_test/logs/build-sysext-$(date +%F).log
~/svsm_test/scripts/build-image.sh       2>&1 | tee -a ~/svsm_test/logs/build-image-$(date +%F).log
~/svsm_test/scripts/build-addon.sh       2>&1 | tee -a ~/svsm_test/logs/build-addon-$(date +%F).log
~/svsm_test/scripts/assemble-esp.sh      2>&1 | tee -a ~/svsm_test/logs/assemble-esp-$(date +%F).log
```

Why this order: `build-image.sh` installs .debs that `build-sysext.sh` fetched; `build-addon.sh` needs the sysext's
root hash and the vendor UKI (PCR 4 depends on it); `assemble-esp.sh` needs the UKI and the add-on. Every stage
is skipped when its output exists; `FORCE=1` rebuilds. Outputs go to `~/svsm_test/svsm-guest/`.

| After changing | Rerun |
| --- | --- |
| the sysext contents (packages, the fraud scorer) | `build-sysext.sh all`, `build-addon.sh`, `assemble-esp.sh`, then step 2 |
| anything in `build-image.sh`, the agent, the verifier CA | `build-image.sh`, `build-addon.sh`, `assemble-esp.sh`, then step 2 |
| `KBS_URL`, `VERIFIER_URL`, `REGISTRAR`, `EVIDENCE_URL` | `build-addon.sh`, `assemble-esp.sh`, then step 2 |
| the firmware (IGVM) | the launch measurement in `svsm-check/reference.json` (`igvmmeasure`) |

## 2. Write the policies from the prediction (before the first boot)

`build-addon.sh` predicts PCR 4 and PCR 12 from the files and writes them to `svsm-guest/addon-reference.json`.
Keylime enforces `svsm-check/policy.json`; the KBS releases only if Keylime's policy is no weaker than
`svsm-check/kbs-policy.json`. PCR 0 is not used: the firmware is covered by the launch measurement, which the
gate and the KBS check on every boot.

```bash
python3 - <<'EOF'
import json, pathlib, re
h = pathlib.Path.home() / "svsm_test"
add = json.load(open(h / "svsm-guest/addon-reference.json"))
pol = add["tpm_policy_additions"]
assert set(pol) == {"4", "12"} and all(re.fullmatch(r"[0-9a-f]{64}", v) for vs in pol.values() for v in vs)
json.dump(pol, open(h / "svsm-check/policy.json", "w"))
kbs = {"required_pcrs": pol, "max_age_seconds": 5, "key_file": str(h / "svsm-guest/keyserve/test-luks.key")}
json.dump(kbs, open(h / "svsm-check/kbs-policy.json", "w"), indent=2)
print(json.dumps(kbs, indent=1))
EOF
```

## 3. Start the verifier side (once per host session, in tmux)

```bash
tmux new -A -s keylime
```

One window or pane each (`Ctrl-b c` opens a new window):

```bash
. ~/svsm_test/keylime-env.sh && keylime_verifier 2>&1 | tee -a ~/svsm_test/logs/verifier-$(date +%F).log
```

```bash
. ~/svsm_test/keylime-env.sh && keylime_registrar
```

```bash
~/svsm_test/keylime-venv/bin/python -I ~/svsm_test/svsm-check/kbs.py 2>&1 | tee -a ~/svsm_test/logs/kbs-$(date +%F).log
```

```bash
python3 -I ~/svsm_test/svsm-check/svsm-attestd.py
```

```bash
python3 -I ~/svsm_test/fraud/bank.py
```

Expect `Listening on 127.0.0.1:8881` (verifier), `Listening on 127.0.0.1:8890` (registrar), a `KBS on
http://127.0.0.1:8767/kbs/v0/ …` line and `bank on 127.0.0.1:8099`. Everything listens on 127.0.0.1 only; the
guest reaches the host's loopback as 10.0.2.2 through QEMU's user-mode network.

## 4. Boot a guest

In a new tmux window:

```bash
~/svsm_test/scripts/launch-vm.sh
```

Nothing has to be typed for attestation. What happens: the agent registers with the registrar,
`svsm-attestd.py` runs `gate-enroll.sh` (fresh nonce, SVSM report, `svsm_ek_check.py`, then `keylime_tenant -c add`
with `policy.json`), Keylime starts receiving quotes, and the guest's `svsm-sysext.service` asks the KBS every 2 s
until the KBS releases the LUKS key; then the sysext is unlocked, verified against the measured root hash and
merged. The KBS window shows a few `REFUSED` lines and then `RELEASED … all checks passed`.

Log in as `root` / `toor`, then:

```bash
systemctl --no-pager status keylime-push-agent svsm-evidence svsm-sysext | grep -E '^●|Active:'
systemd-sysext status
fraudscore
```

`fraudscore` fetches the bank's batch, scores it with the confidential model from the sysext and posts the scores
back; the bank window prints how many injected frauds were caught.

Quit QEMU with `Ctrl-a x`. About a minute later `svsm-attestd.py` retires the agent, so the next boot can
register its new vTPM. The guest's journal lives in RAM: collect what you want to keep before quitting.

## 5. Where the evidence is kept

| What | Where |
| --- | --- |
| every gate run: nonce, evidence, check result, gate log | `svsm-check/runs/<UTC time>/` |
| every KBS request: request, SVSM check, Keylime status, decision | `svsm-check/kbs-runs/<UTC time>/` |
| service logs | `logs/` |

## 6. The timing experiment (E28)

Stop `svsm-attestd.py` first: the timing kit runs the gate itself. See `bench/README.md`.

## 7. Common problems

| Symptom | Cause, fix |
| --- | --- |
| registrar: `Rejected attempt to re-register agent … with different TPM identity` | the previous boot's agent is still registered and `svsm-attestd.py` is not running: start it, or `keylime_tenant -c delete -u d432fbb3-d2f1-4a97-9ef7-75bd81c00000` and `-c regdelete -u …` |
| KBS: `REFUSED … 'FAIL'` | PCR 4 or 12 differ from the policy: rerun step 2 after a rebuild |
| KBS: `REFUSED … SVSM report check failed (exit 2): input error: … certs/ark.pem` on the first requests of a fresh clone | the AMD certificate cache `svsm-check/certs/` is empty; the gate downloads ARK, ASK and VCEK on its first run, the KBS only reads them. Harmless: the KBS refuses until then and releases once the gate has run |
| gate: `FAIL measurement allowed` | the IGVM's launch measurement is not in `svsm-check/reference.json` |
| gate: input error, KDS HTTP 429 | AMD's key server rate-limits VCEK downloads; wait (the certificates are cached in `svsm-check/certs/`) |
| `systemctl restart svsm-sysext` in the guest merges nothing | known limit: a re-merge needs a reboot |
| `keylime_tenant`: `'tls_dir' option is not set` | the shell has not sourced `keylime-env.sh` |
