#!/bin/bash
# run-ab.sh -- E28 follow-up (2026-12-09): debug vs release OVMF on the current image, interleaved.
# Per round, for each VARIANT (default "debug release"): plain, nosvsm, svsm.
# ATTEST=0 (default): boot timing only (no gate, no key; guest block right after login).
# ATTEST=1: the svsm boots go through the full chain like run-series.sh (agent deleted first,
#   attest-auto.sh runs the gate at registration, the guest waits until svsm-sysext is done).
#   Needs the verifier, registrar and KBS running, svsm-attestd stopped, and the launch measurement
#   of every IGVM used in svsm-check/reference.json.
# Output: $OUT/<variant>/<label>-NN.*  ->  analyse.py on each folder.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SVSM_TEST="${SVSM_TEST:-$(dirname "$HERE")}"
ROUNDS="${ROUNDS:-5}"; VARIANTS="${VARIANTS:-debug release}"; ATTEST="${ATTEST:-0}"; GUEST_WAIT="${GUEST_WAIT:-300}"
OUT="${OUT:-$SVSM_TEST/logs/e28-fw-$(date +%F)}"
REL="$SVSM_TEST/release-fw"
DBG_OVMF="$SVSM_TEST/OVMF_COCONUT.fd";               REL_OVMF="$REL/OVMF_RELEASE.fd"
DBG_IGVM="$SVSM_TEST/svsm-v71/bin/coconut-qemu.igvm"; REL_IGVM="$REL/coconut-qemu-release.igvm"
ESP_NOSVSM="$REL/esp-nosvsm-current.img"
U=d432fbb3-d2f1-4a97-9ef7-75bd81c00000
for f in "$DBG_OVMF" "$REL_OVMF" "$DBG_IGVM" "$REL_IGVM" "$ESP_NOSVSM" "$HERE/qemu-stamp.conf"; do
    [[ -f "$f" ]] || { echo "missing $f"; exit 2; }
done
# shellcheck source=/dev/null
. "$SVSM_TEST/keylime-env.sh"
if [[ $ATTEST == 1 ]]; then
    ss -ltn | grep -q ':8767 ' || { echo "the KBS is not listening on 8767"; exit 2; }
    ss -ltn | grep -q ':8881 ' || { echo "the Keylime verifier is not listening on 8881"; exit 2; }
    pgrep -f svsm-attestd.py >/dev/null && { echo "stop svsm-attestd first (Ctrl-C in its window)"; exit 2; }
fi
for v in $VARIANTS; do mkdir -p "$OUT/$v"; done
{ echo "== run-ab ROUNDS=$ROUNDS VARIANTS='$VARIANTS' ATTEST=$ATTEST $(date -u +%FT%TZ) MEM=4G host $(hostname) kernel $(uname -r)"
  sha256sum "$DBG_OVMF" "$REL_OVMF" "$DBG_IGVM" "$REL_IGVM" "$ESP_NOSVSM" \
            "$SVSM_TEST/svsm-guest/esp-verity.img" "$SVSM_TEST/svsm-guest/rootfs.img" "$SVSM_TEST/svsm-check/reference.json"; } | tee -a "$OUT/series.log"
boot() {   # boot VARIANT LABEL INDEX
    local v=$1 c=$2 i=$3 ovmf igvm launch P wait=0 ap=""
    if [[ $v == debug ]]; then ovmf=$DBG_OVMF; igvm=$DBG_IGVM; else ovmf=$REL_OVMF; igvm=$REL_IGVM; fi
    P="$OUT/$v/$c-$(printf %02d "$i")"
    echo "== $v $c boot $i $(date -u +%T)" | tee -a "$OUT/series.log"
    sudo -v || exit 2
    case $c in
        svsm)   launch="$SVSM_TEST/launch-vm.sh"
                keylime_tenant -c delete -u "$U" >/dev/null 2>&1; keylime_tenant -c regdelete -u "$U" >/dev/null 2>&1
                if [[ $ATTEST == 1 ]]; then "$HERE/attest-auto.sh" "$P.attest.log" & ap=$!; wait=$GUEST_WAIT; fi ;;
        nosvsm) launch="$HERE/launch-vm-nosvsm.sh" ;;
        plain)  launch="$HERE/launch-vm-plain.sh" ;;
    esac
    sudo env HOME="$HOME" QEMU="$HERE/qemu-stamp.sh" OVMF_FD="$ovmf" IGVM="$igvm" NOSVSM_ESP="$ESP_NOSVSM" MEM=4G \
        python3 -I "$HERE/bootlog.py" --out "$P" --debugcon-fifo "$HERE/debugcon.fifo" \
        --login root:toor --guest-wait "$wait" --quit --timeout 900 -- "$launch" < /dev/null
    if [[ -n $ap ]]; then
        for _ in $(seq 60); do kill -0 "$ap" 2>/dev/null || break; sleep 1; done
        kill "$ap" 2>/dev/null; pkill -f "$SVSM_TEST/svsm-check/fileserver.py" 2>/dev/null
        wait "$ap" 2>/dev/null; echo "   attest-auto exit $?" | tee -a "$OUT/series.log"
    fi
    if ! python3 -I -c 'import json,sys; m=json.load(open(sys.argv[1])); sys.exit(0 if str(m.get("end_reason","")).startswith("guest block done") and m.get("guest_block") else 1)' "$P.meta.json"; then
        echo "== $v $c boot $i FAILED; last console lines:" | tee -a "$OUT/series.log"
        tail -n 8 "$P.console.tsv" | cut -f2- | tee -a "$OUT/series.log"; exit 1
    fi
    echo "   ok" | tee -a "$OUT/series.log"; sleep 5
}
for ((i = 1; i <= ROUNDS; i++)); do
    for v in $VARIANTS; do for c in plain nosvsm svsm; do boot "$v" "$c" "$i"; done; done
done
keylime_tenant -c delete -u "$U" >/dev/null 2>&1; keylime_tenant -c regdelete -u "$U" >/dev/null 2>&1
for v in $VARIANTS; do echo "== done; analyse: python3 $HERE/analyse.py $OUT/$v --skip-first" | tee -a "$OUT/series.log"; done
