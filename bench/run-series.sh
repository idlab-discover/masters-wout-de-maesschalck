#!/bin/bash
# run-series.sh: E28, N boots of one configuration in a row with per-boot timing logs.
#   svsm N    the attested configuration (agent deleted first, attest-auto.sh runs the gate, waits for the sysext)
#   plain N   ordinary KVM VM;   nosvsm N   SEV-SNP without SVSM (OVMF_FD needed)
# Needs for svsm: verifier, registrar and KBS running. Output: $OUT/<label>-NN.*, then analyse.py.
# Settings: OUT, OVMF_FD, MEM, GUEST_WAIT (300), TIMEOUT (900), PAUSE (5), START (1)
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

# Free-port search from before the port forward was removed (2026-12-04); no longer needed, kept as measured.
port_busy() { ss -Hltn | awk '{print $4}' | grep -q ":$1\$"; }
if [[ -z "${SSH_PORT:-}" ]]; then
    for p in $(seq 2222 2299); do port_busy "$p" || { SSH_PORT=$p; break; }; done
fi
[[ -n "${SSH_PORT:-}" ]] || { echo "no free port in 2222-2299 for the slirp forward"; exit 2; }
port_busy "$SSH_PORT" && { echo "port $SSH_PORT is in use (slirp forward); set SSH_PORT to a free one"; exit 2; }

case "$LABEL" in
    svsm)   LAUNCH=("$SVSM_TEST/scripts/launch-vm.sh"); WAIT="$GUEST_WAIT" ;;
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
  sha256sum "$SVSM_TEST/scripts/launch-vm.sh" "$HERE/launch-vm-nosvsm.sh" "$HERE/launch-vm-plain.sh" "$SVSM_TEST/svsm-guest/esp-verity.img" \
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
    # bootlog.py runs as root so the launcher's sudo needs no password in its pseudo-terminal; HOME stays yours.
    sudo env HOME="$HOME" QEMU="$HERE/qemu-stamp.sh" SSH_PORT="$SSH_PORT" ${OVMF_FD:+OVMF_FD="$OVMF_FD"} ${MEM:+MEM="$MEM"} \
        python3 -I "$HERE/bootlog.py" --out "$P" --debugcon-fifo "$HERE/debugcon.fifo" \
        --login root:toor --guest-wait "$WAIT" --quit --timeout "$TIMEOUT" -- "${LAUNCH[@]}" < /dev/null
    if [[ -n "$AP" ]]; then
        for _ in $(seq 60); do kill -0 "$AP" 2>/dev/null || break; sleep 1; done
        kill "$AP" 2>/dev/null; pkill -f "$SVSM_TEST/svsm-check/fileserver.py" 2>/dev/null
        wait "$AP" 2>/dev/null; echo "   attest-auto exit $?" | tee -a "$OUT/series.log"
    fi
    # A boot only counts if the guest block came back; anything else stops the series.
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
