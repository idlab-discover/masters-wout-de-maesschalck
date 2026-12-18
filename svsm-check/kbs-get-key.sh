#!/bin/bash
# kbs-get-key.sh KBS_URL OUTFILE -- in the GUEST: one attempt to get the extensions-disk key from the KBS.
#
#   1. GET  $KBS_URL/kbs/v0/challenge         -> n (64 bytes, chosen by the KBS)
#   2. fresh RSA-3072 key pair (sk, pk) in RAM (/run); pk as DER SubjectPublicKeyInfo
#   3. SVSM report via configfs-tsm with inblob = SHA-512(n || pk.der): the SVSM sets
#      REPORT_DATA = SHA-512(inblob || manifest), so one AMD-signed report binds the KBS's nonce,
#      this key pair and the vTPM EK in the manifest
#   4. POST $KBS_URL/kbs/v0/key  report + manifest + pk + n + agent UUID (a gzip'ed tar)
#   5. 200: the body is the key, RSA-OAEP-SHA256-encrypted to pk -> decrypt with sk into OUTFILE
#      403: the KBS's reason is printed; exit 1 (the caller retries with a new nonce and key pair)
# The private key never leaves /run and is deleted on exit. Exit 0 only when OUTFILE holds the key.
set -euo pipefail
KBS="${1:?usage: kbs-get-key.sh KBS_URL OUTFILE}"; KBS="${KBS%/}"
OUT="${2:?usage: kbs-get-key.sh KBS_URL OUTFILE}"
TSM="${TSM:-/sys/kernel/config/tsm/report}"
AGENT_CONF="${AGENT_CONF:-/usr/lib/keylime/agent.conf}"

say() { echo "kbs: $*"; }
W=$(mktemp -d /run/svsm-kbs.XXXXXX)          # tmpfs, mode 0700
R=""
cleanup() { if [[ -n "$R" ]]; then rmdir "$R" 2>/dev/null || true; fi; rm -rf "$W"; }
trap cleanup EXIT
cd "$W"
umask 077

UUID=$(sed -n 's/^uuid *= *"\(.*\)"$/\1/p' "$AGENT_CONF" | head -n1)
[[ -n "$UUID" ]] || { say "no agent uuid in $AGENT_CONF" >&2; exit 1; }
printf '%s\n' "$UUID" > agent_uuid

curl -fsS --max-time 10 -o nonce.bin "$KBS/kbs/v0/challenge"
[[ $(stat -c %s nonce.bin) -eq 64 ]] || { say "challenge is not 64 bytes" >&2; exit 1; }

openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:3072 -out sk.pem 2>/dev/null
openssl pkey -in sk.pem -pubout -outform DER -out pk.der
cat nonce.bin pk.der | openssl dgst -sha512 -binary > inblob.bin
[[ $(stat -c %s inblob.bin) -eq 64 ]] || { say "inblob is not 64 bytes" >&2; exit 1; }

[[ -d "$TSM" ]] || mount -t configfs none /sys/kernel/config
R="$TSM/kbs-$$"
mkdir "$R"
echo svsm > "$R/service_provider"                # through the SVSM at VMPL 0: the report covers the vTPM
echo 00000000-0000-0000-0000-000000000000 > "$R/service_guid"
cat inblob.bin > "$R/inblob"
gen=$(cat "$R/generation")
cat "$R/outblob" > report.bin
cat "$R/manifestblob" > manifest.bin
[[ $(cat "$R/generation") == "$gen" ]] || { say "configfs generation changed, retry" >&2; exit 1; }
rmdir "$R"; R=""

tar czf request.tgz report.bin manifest.bin pk.der nonce.bin agent_uuid
code=$(curl -sS --max-time 60 -o reply.bin -w '%{http_code}' -H 'Content-Type: application/gzip' \
            --data-binary @request.tgz "$KBS/kbs/v0/key") || { say "KBS not reachable" >&2; exit 1; }
if [[ "$code" != 200 ]]; then
    say "HTTP $code: $(head -c 300 reply.bin | tr -d '\r' | head -n1)" >&2
    exit 1
fi
openssl pkeyutl -decrypt -inkey sk.pem -in reply.bin -out key.bin \
    -pkeyopt rsa_padding_mode:oaep -pkeyopt rsa_oaep_md:sha256 -pkeyopt rsa_mgf1_md:sha256
[[ -s key.bin ]] || { say "empty key" >&2; exit 1; }
cat key.bin > "$OUT"
say "key released by the KBS ($(stat -c %s key.bin) bytes, agent $UUID)"
