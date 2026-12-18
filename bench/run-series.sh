#!/bin/bash
# run-series.sh -- E27: boot the CVM N times in a row and log the timings of every boot.
#
#   run-series.sh svsm   N    the attested configuration (launch-vm.sh, unchanged): before each boot
#                             the previous agent is deleted (runbook B2), attest-auto.sh runs the gate
#                             as soon as the agent registers, the guest waits until svsm-sysext is
#                             done (key released, merged), then QEMU is quit.
#   run-series.sh plain N     an ordinary KVM VM: launch-vm-plain.sh (same guest, no SEV-SNP, no SVSM).
#   run-series.sh nosvsm N    the baseline: launch-vm-nosvsm.sh (same guest, no SVSM, OVMF_FD needed);
#                             the guest block is taken right after login, then QEMU is quit.
#
# Needs for "svsm": the Keylime verifier + registrar and the KBS running (runbook B1, B2b).
# Output: $OUT/<label>-NN.{console.tsv,debugcon.tsv,meta.json[,attest.log]}; then analyse.py.
# Settings: OUT (default ~/svsm_test/logs/e27-<date>), OVMF_FD (nosvsm), MEM, GUEST_WAIT (svsm, 300),
#           TIMEOUT (per boot, 900), PAUSE (s between boots, 5), START (first index, 1)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SVSM_TEST="${SVSM_TEST:-$(dirname "$HERE")}"
LABEL="${1:?usage: run-series.sh svsm|nosvsm|plain N}"
N="${2:?usage: run-series.sh svsm|nosvsm|plain N}"
OUT="${OUT:-$SVSM_TEST/logs/e27-$(date +%F)}"
GUEST_WAIT="${GUEST_WAIT:-300}"
TIMEOUT="${TIMEOUT:-900}"
PAUSE="${PAUSE:-5}"
START="${START:-1}"
U=d432fbb3-d2f1-4a97-9ef7-75bd81c00000
mkdir -p "$OUT"

# The launchers forward a host port to the guest's port 22 (slirp). If that port is taken (another
# VM on this shared host), QEMU exits at once ("Could not set up host forwarding rule"): seen
# 2026-11-21 with 2222. Pick the first free port from 2222 on unless SSH_PORT is set.
port_busy() { ss -Hltn | awk '{print $4}' | grep -q ":$1\$"; }
if [[ -z "${SSH_PORT:-}" ]]; then
    for p in $(seq 2222 2299); do port_busy "$p" || { SSH_PORT=$p; break; }; done
fi
[[ -n "${SSH_PORT:-}" ]] || { echo "no free port in 2222-2299 for the slirp forward"; exit 2; }
port_busy "$SSH_PORT" && { echo "port $SSH_PORT is in use (slirp forward); set SSH_PORT to a free one"; exit 2; }

case "$LABEL" in
    svsm)   LAUNCH=("$SVSM_TEST/launch-vm.sh"); WAIT="$GUEST_WAIT" ;;
    nosvsm) LAUNCH=("$HERE/launch-vm-nosvsm.sh"); WAIT=0
            [[ -n "${OVMF_FD:-}" ]] || { echo "set OVMF_FD for the nosvsm series"; exit 2; } ;;
    plain)  LAUNCH=("$HERE/launch-vm-plain.sh"); WAIT=0
            [[ -n "${OVMF_FD:-}" ]] || { echo "set OVMF_FD for the plain series"; exit 2; } ;;
    *)      echo "label must be svsm, nosvsm or plain"; exit 2 ;;
esac
[[ -f "$HERE/qemu-stamp.conf" ]] || { echo "missing $HERE/qemu-stamp.conf (REAL=<the real QEMU>)"; exit 2; }
if [[ "$LABEL" == svsm ]]; then
    # shellcheck source=/dev/null
    . "$SVSM_TEST/keylime-env.sh"
    ss -ltn | grep -q ':8767 ' || { echo "the KBS is not listening on 8767 (runbook B2b)"; exit 2; }
    ss -ltn | grep -q ':8881 ' || { echo "the Keylime verifier is not listening on 8881 (runbook B1)"; exit 2; }
fi
{ echo "== run-series $LABEL N=$N $(date -u +%FT%TZ) host $(hostname) kernel $(uname -r)"
  echo "   MEM=${MEM:-4G} OVMF_FD=${OVMF_FD:-} GUEST_WAIT=$WAIT SSH_PORT=$SSH_PORT"
  sha256sum "$SVSM_TEST/launch-vm.sh" "$HERE/launch-vm-nosvsm.sh" "$HERE/launch-vm-plain.sh" "$SVSM_TEST/svsm-guest/esp-verity.img" \
            "$SVSM_TEST/svsm-guest/rootfs.img" "$HERE/esp-nosvsm.img" ${OVMF_FD:+"$OVMF_FD"} 2>/dev/null; } | tee -a "$OUT/series.log"

for ((i = START; i < START + N; i++)); do
    P="$OUT/$LABEL-$(printf %02d "$i")"
    echo "== boot $i ($P) $(date -u +%T)" | tee -a "$OUT/series.log"
    sudo -v || exit 2                                   # keep sudo's ticket fresh: no password prompt mid-boot
    AP=""
    if [[ "$LABEL" == svsm ]]; then
        keylime_tenant -c delete -u "$U" >/dev/null 2>&1
        keylime_tenant -c regdelete -u "$U" >/dev/null 2>&1
        "$HERE/attest-auto.sh" "$P.attest.log" &
        AP=$!
    fi
    # bootlog.py runs as root: the launcher's own "sudo" then needs no password inside bootlog's
    # pseudo-terminal (sudo's ticket belongs to THIS terminal). HOME stays yours, so the launchers
    # find ~/bin/qemu-svsm-v71 and ~/igvminst as usual; the output files are chowned back to you.
    sudo env HOME="$HOME" QEMU="$HERE/qemu-stamp.sh" SSH_PORT="$SSH_PORT" ${OVMF_FD:+OVMF_FD="$OVMF_FD"} ${MEM:+MEM="$MEM"} \
        python3 -I "$HERE/bootlog.py" --out "$P" --debugcon-fifo "$HERE/debugcon.fifo" \
        --login root:toor --guest-wait "$WAIT" --quit --timeout "$TIMEOUT" -- "${LAUNCH[@]}" < /dev/null
    if [[ -n "$AP" ]]; then
        for _ in $(seq 60); do kill -0 "$AP" 2>/dev/null || break; sleep 1; done
        kill "$AP" 2>/dev/null; pkill -f "$SVSM_TEST/svsm-check/fileserver.py" 2>/dev/null
        wait "$AP" 2>/dev/null; echo "   attest-auto exit $?" | tee -a "$OUT/series.log"
    fi
    # A boot only counts if the harness got the guest block (login worked, guest answered).
    # Anything else (QEMU exited early, timeout) stops the series instead of producing N empty runs.
    verdict=$(python3 -I -c 'import json,sys; m=json.load(open(sys.argv[1])); print(m.get("end_reason"), len(m.get("guest_block", [])))' "$P.meta.json" 2>/dev/null)
    if [[ "$verdict" != "guest block done "* || "${verdict##* }" == 0 ]]; then
        echo "== boot $i FAILED ($verdict): stopping the series. Last console lines:" | tee -a "$OUT/series.log"
        tail -n 8 "$P.console.tsv" | cut -f2- | tee -a "$OUT/series.log"
        exit 1
    fi
    echo "   boot $i ok" | tee -a "$OUT/series.log"
    sleep "$PAUSE"
done
if [[ "$LABEL" == svsm ]]; then
    keylime_tenant -c delete -u "$U" >/dev/null 2>&1
    keylime_tenant -c regdelete -u "$U" >/dev/null 2>&1
fi
echo "== done; analyse: python3 $HERE/analyse.py $OUT" | tee -a "$OUT/series.log"
