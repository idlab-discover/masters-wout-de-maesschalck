#!/bin/bash
# collect-svsm-evidence.sh -- in the GUEST: get an SVSM attestation report for the
# VERIFIER's nonce and hand it back to the host.
#
# Why the verifier picks the nonce: REPORT_DATA = SHA-512(nonce || manifest). If the
# verifier chose the nonce just before asking, (1) it can recompute REPORT_DATA itself,
# and (2) the report can't be an old one replayed: it was made after the question.
#
# Flow: download nonce.bin from the host -> configfs-tsm request through the SVSM
# (service_provider=svsm, null GUID = all services) -> report.bin (outblob, signed by
# the AMD-SP at VMPL0), manifest.bin (manifestblob), aux.bin (auxblob, certs if the
# host supplies them; empty on cc-education1) -> evidence.tgz uploaded to the host.
# Linux ABI: Documentation/ABI/testing/configfs-tsm-report.
set -euo pipefail
H="${H:-http://10.0.2.2:8765}"                 # host file server (slirp: 10.0.2.2 = host's 127.0.0.1)
TSM="${TSM:-/sys/kernel/config/tsm/report}"
D="${D:-/root/svsm-evidence}"

mkdir -p "$D" && cd "$D"
rm -f report.bin manifest.bin aux.bin nonce.bin info.txt evidence.tgz

curl -fsS -o nonce.bin "$H/nonce.bin"
[[ $(stat -c %s nonce.bin) -eq 64 ]] || { echo "nonce.bin must be 64 bytes" >&2; exit 1; }

[[ -d "$TSM" ]] || mount -t configfs none /sys/kernel/config
R="$TSM/svsm-$$"                                # own instance directory (shared namespace)
mkdir "$R"
trap 'rmdir "$R" 2>/dev/null || true' EXIT

echo svsm > "$R/service_provider"               # route through the SVSM at VMPL0
echo 00000000-0000-0000-0000-000000000000 > "$R/service_guid"
cat nonce.bin > "$R/inblob"
gen=$(cat "$R/generation")                      # bumps on every write to this instance
cat "$R/outblob" > report.bin                   # reading triggers the request to the AMD-SP
cat "$R/manifestblob" > manifest.bin
cat "$R/auxblob" > aux.bin 2>/dev/null || : > aux.bin
# If generation changed, someone else wrote to this instance between our write and
# our reads, and the blobs may not belong to our nonce.
[[ $(cat "$R/generation") == "$gen" ]] || { echo "configfs generation changed, retry" >&2; exit 1; }

{
  echo "collected  $(date -u +%FT%TZ)"
  echo "provider   $(cat "$R/provider")"
  echo "generation $gen"
  echo "kernel     $(uname -r)"
  echo "sizes      report=$(stat -c %s report.bin) manifest=$(stat -c %s manifest.bin) aux=$(stat -c %s aux.bin)"
  echo "sha256     $(sha256sum report.bin manifest.bin nonce.bin | awk '{printf "%s=%s ", $2, substr($1,1,16)}')"
} | tee info.txt

tar czf evidence.tgz report.bin manifest.bin aux.bin nonce.bin info.txt
curl -fsS -T evidence.tgz "$H/evidence.tgz" && echo "uploaded evidence.tgz to the host"
