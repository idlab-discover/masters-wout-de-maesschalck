#!/bin/bash
# qemu-stamp.sh -- stand-in for QEMU, used only by the E27 timing runs (run-series.sh sets QEMU=<this>).
#
# launch-vm.sh and launch-vm-nosvsm.sh call "$QEMU" (under sudo). This wrapper
#   1. prints "@@QEMU_EXEC <epoch>" on the console just before it execs the real QEMU, so bootlog.py
#      knows when QEMU itself started (not when the launcher started: it sleeps 2 s first);
#   2. if bootlog.py created the FIFO debugcon.fifo next to this file, points QEMU's -debugcon at it
#      instead of the file, so the OVMF/SVSM debug lines get timestamps too.
# Nothing else in the command line changes. Calls without -machine (launch-vm.sh's slirp probe
# "-netdev help") pass straight through. The real QEMU comes from qemu-stamp.conf (REAL=...),
# because sudo drops the caller's environment.
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REAL=""
# shellcheck source=/dev/null
[[ -f "$DIR/qemu-stamp.conf" ]] && . "$DIR/qemu-stamp.conf"
[[ -x "$REAL" ]] || { echo "qemu-stamp.sh: REAL QEMU not set or not executable (see $DIR/qemu-stamp.conf)" >&2; exit 127; }
FIFO="$DIR/debugcon.fifo"

args=("$@")
launch=0
for a in "${args[@]}"; do [[ "$a" == -machine ]] && launch=1; done
if (( launch )) && [[ -p "$FIFO" ]]; then
    for i in "${!args[@]}"; do
        if [[ "${args[$i]}" == -debugcon ]]; then args[i+1]="file:$FIFO"; fi
    done
fi
(( launch )) && echo "@@QEMU_EXEC $(date +%s.%N)"
exec "$REAL" "${args[@]}"
