#!/bin/bash
# attest-auto.sh: E28, starts gate-enroll.sh the moment the agent's registrar row is active and logs
# "<event> <host epoch> [details]" lines. Usage: attest-auto.sh LOGFILE   Settings: UUID REGDB GATE MAXWAIT (600)
set -uo pipefail
LOG="${1:?usage: attest-auto.sh LOGFILE}"
UUID="${UUID:-d432fbb3-d2f1-4a97-9ef7-75bd81c00000}"
REGDB="${REGDB:-$HOME/svsm_test/keylime-state/reg_data.sqlite}"
GATE="${GATE:-$HOME/svsm_test/svsm-check/gate-enroll.sh}"
MAXWAIT="${MAXWAIT:-600}"
now() { date +%s.%N; }

echo "start $(now)" > "$LOG"                     # a fresh log per boot (2026-11-21: appending mixed boots)
t_end=$(( $(date +%s) + MAXWAIT ))
until python3 -I - "$REGDB" "$UUID" <<'EOF'
import sqlite3, sys
try:
    con = sqlite3.connect(f"file:{sys.argv[1]}?mode=ro", uri=True)
    row = con.execute("SELECT active FROM registrarmain WHERE agent_id = ?", (sys.argv[2],)).fetchone()
except sqlite3.Error:
    sys.exit(1)
sys.exit(0 if row and row[0] else 1)
EOF
do
    if (( $(date +%s) > t_end )); then echo "registered_timeout $(now)" >> "$LOG"; exit 2; fi
    sleep 0.2
done
echo "registered $(now)" >> "$LOG"
echo "gate_start $(now)" >> "$LOG"
"$GATE" </dev/null > "$LOG.gate.out" 2>&1
rc=$?
echo "gate_end $(now) rc=$rc" >> "$LOG"
run=$(sed -n 's/^== gate-enroll .* run \(.*\)$/\1/p' "$LOG.gate.out" | head -n 1)
echo "gate_run $(now) $run" >> "$LOG"
exit "$rc"
