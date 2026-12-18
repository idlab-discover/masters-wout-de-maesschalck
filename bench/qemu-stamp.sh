#!/bin/bash
# qemu-stamp.sh: stand-in for QEMU in the E28 runs. Prints "@@QEMU_EXEC <epoch>", points -debugcon at bootlog.py's
# FIFO if it exists, then execs the real QEMU (REAL= in qemu-stamp.conf, because sudo drops the environment).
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
