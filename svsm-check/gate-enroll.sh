#!/bin/bash
# gate-enroll.sh -- enroll the Keylime push agent ONLY if its vTPM is genuine.
#
# Keylime 7.14.3 in push mode makes no EK trust decision (any TPM is accepted).
# This gate puts svsm_ek_check.py in front of `keylime_tenant -c add`:
#
#   1. the agent must be registered (registrar did credential activation: AK <-> EK)
#   2. fresh 64-byte nonce, served with the guest collector by fileserver.py;
#      you paste ONE line in the guest console (no SSH into the guest), the
#      guest uploads evidence.tgz (SVSM report for OUR nonce + manifest)
#   3. svsm_ek_check.py: AMD chain -> report (VMPL 0, measurement, TCB) ->
#      REPORT_DATA == sha512(nonce || manifest) -> manifest EK == registered EK
#   4. exit 0 (PASS) -> tenant -c add --push-model --tpm_policy <policy.json>
#      exit 1 (FAIL) -> tenant -c regdelete, stop
#      exit 2 (input error, e.g. AMD KDS rate limit) -> keep registration, stop
#
# Why this is sound: between step 3 and 4 the registrar refuses a different EK
# for the same UUID (Keylime 7.14.3, registrar_agent.py), so the EK we checked
# stays the EK whose AK Keylime will trust.
#
# Every run gets its own folder runs/<UTC time>/ with nonce, evidence, the
# checker's result.json and gate.log: material for the evaluation chapter.
#
# Usage (host, in the tmux "keylime" session, after the agent registered):
#   ~/svsm_test/svsm-check/gate-enroll.sh
# Settings (environment): UUID, POLICY, REFERENCE, CERTS, REGDB, PY, TENANT,
#   TIMEOUT (seconds to wait for the guest, default 300), FETCH=0 (no KDS downloads)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
UUID="${UUID:-d432fbb3-d2f1-4a97-9ef7-75bd81c00000}"
POLICY="${POLICY:-$HERE/policy.json}"
REFERENCE="${REFERENCE:-$HERE/reference.json}"
CERTS="${CERTS:-$HERE/certs}"
REGDB="${REGDB:-$HOME/svsm_test/keylime-state/reg_data.sqlite}"
TIMEOUT="${TIMEOUT:-300}"
FETCH="${FETCH:-1}"
GUEST_URL="http://10.0.2.2:8765"   # the host's 127.0.0.1:8765 as seen from the guest (slirp)

# Keylime's config/env (venv, KEYLIME_DIR, push mode) if this shell doesn't have it yet
if [[ -z "${KEYLIME_DIR:-}" && -f "$HOME/svsm_test/keylime-env.sh" ]]; then
    # shellcheck disable=SC1091
    . "$HOME/svsm_test/keylime-env.sh"
fi
PY="${PY:-$HOME/svsm_test/keylime-venv/bin/python}"
TENANT="${TENANT:-keylime_tenant}"

die() { echo "GATE: $*" >&2; exit 2; }
for f in "$HERE/svsm_ek_check.py" "$HERE/collect-svsm-evidence.sh" "$HERE/fileserver.py" \
         "$REFERENCE" "$POLICY" "$REGDB"; do
    [[ -e "$f" ]] || die "missing $f"
done
[[ -x "$PY" ]] || die "no Python at $PY (set PY=...)"
command -v "$TENANT" >/dev/null || die "$TENANT not found (source ~/svsm_test/keylime-env.sh)"

RUN="$HERE/runs/$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$RUN"
exec > >(tee -a "$RUN/gate.log") 2>&1        # everything below is also logged
echo "== gate-enroll $(date -u +%FT%TZ)  agent $UUID  run $RUN"

# --- 0. the PCR policy: validate it now, not after the guest step -----------
TPM_POLICY="$("$PY" -I - "$POLICY" <<'EOF'
import json, re, sys
pol = json.load(open(sys.argv[1]))
assert isinstance(pol, dict) and pol, "policy must be a non-empty JSON object"
for pcr, vals in pol.items():
    assert pcr.isdigit() and int(pcr) <= 23, f"bad PCR number {pcr!r}"
    assert int(pcr) not in (10, 16), f"PCR {pcr} is reserved by Keylime (IMA / data PCR)"
    vals = [vals] if isinstance(vals, str) else vals
    for v in vals:
        assert re.fullmatch(r"[0-9a-fA-F]{64}", v), f"PCR {pcr}: not a sha256 hex value: {v!r}"
    pol[pcr] = [v.lower() for v in vals]
print(json.dumps(pol, separators=(",", ":")))
EOF
)" || die "invalid $POLICY"
echo "== 0. PCR policy: $TPM_POLICY"

# --- 1. registered? ----------------------------------------------------------
echo "== 1. registrar record"
"$PY" -I - "$REGDB" "$UUID" <<'EOF' || die "agent not registered (yet): start it in the guest, then rerun"
import base64, hashlib, sqlite3, sys
con = sqlite3.connect(f"file:{sys.argv[1]}?mode=ro", uri=True)   # read-only
row = con.execute("SELECT active, ek_tpm FROM registrarmain WHERE agent_id = ?", (sys.argv[2],)).fetchone()
if row is None:
    sys.exit("   no registrar entry for this UUID")
active, ek = row
if not active:
    sys.exit("   entry exists but is not active (credential activation not completed)")
tpmt = base64.b64decode(ek)[2:]
print(f"   registered and active; EK sha256 {hashlib.sha256(tpmt).hexdigest()[:16]}...")
EOF

# --- 2. nonce + file server, wait for the guest --------------------------------
echo "== 2. verifier nonce + evidence from the guest"
cp "$HERE/collect-svsm-evidence.sh" "$RUN/"
head -c 64 /dev/urandom > "$RUN/nonce.bin"
echo "   nonce sha256 $(sha256sum "$RUN/nonce.bin" | cut -c1-16)..."
( cd "$RUN" && exec python3 "$HERE/fileserver.py" ) > "$RUN/fileserver.log" 2>&1 &
FS_PID=$!
trap 'kill "$FS_PID" 2>/dev/null || true' EXIT
sleep 1
kill -0 "$FS_PID" 2>/dev/null || die "file server didn't start (port 8765 busy? see $RUN/fileserver.log)"

cat <<EOF

   >>> In the GUEST console (tmux window 1), paste this one line:

cd /root && curl -fsSO $GUEST_URL/collect-svsm-evidence.sh && bash collect-svsm-evidence.sh

   Waiting up to ${TIMEOUT}s for evidence.tgz ...
EOF
waited=0
# "tar can read the whole archive" = the upload is complete, not half-written
until [[ -s "$RUN/evidence.tgz" ]] && tar tzf "$RUN/evidence.tgz" >/dev/null 2>&1; do
    sleep 0.2; waited=$((waited + 1))          # E27: was every 2 s
    (( waited < TIMEOUT * 5 )) || die "no evidence after ${TIMEOUT}s; registration kept, rerun the gate"
done
kill "$FS_PID" 2>/dev/null || true
echo "   evidence.tgz received after ~$((waited / 5))s"

mkdir -p "$RUN/evidence"
tar xzf "$RUN/evidence.tgz" -C "$RUN/evidence"
if cmp -s "$RUN/nonce.bin" "$RUN/evidence/nonce.bin"; then
    echo "   guest used our nonce"
else
    echo "   WARNING: the guest's nonce.bin differs from ours (REPORT_DATA will decide)"
fi
cp "$RUN/nonce.bin" "$RUN/evidence/nonce.bin"   # check against OUR nonce, never the guest's copy

# --- 3. the check -------------------------------------------------------------
echo "== 3. svsm_ek_check.py"
fetch=(); [[ "$FETCH" == 1 ]] && fetch=(--fetch)
set +e
"$PY" -I "$HERE/svsm_ek_check.py" --evidence "$RUN/evidence" --certs "$CERTS" \
    --reference "$REFERENCE" --registrar-db "$REGDB" --agent-id "$UUID" \
    "${fetch[@]}" --json "$RUN/result.json"
verdict=$?
set -e

# --- 4. decide ------------------------------------------------------------------
echo "== 4. decision"
case "$verdict" in
0)
    echo "   PASS -> enrolling at the verifier with the PCR policy"
    if "$TENANT" -c add --push-model -u "$UUID" --tpm_policy "$TPM_POLICY"; then
        echo "GATE: ENROLLED (check: $TENANT -c cvstatus -u $UUID)"
        exit 0
    fi
    echo "GATE: check passed but 'tenant -c add' failed (already enrolled? run: $TENANT -c delete -u $UUID)" >&2
    exit 3 ;;
1)
    echo "   FAIL -> NOT enrolling; removing the registration"
    "$TENANT" -c regdelete -u "$UUID" || true
    echo "GATE: REJECTED (details above and in $RUN/result.json)"
    exit 1 ;;
*)
    die "checker input error (exit $verdict); registration kept, fix and rerun" ;;
esac
