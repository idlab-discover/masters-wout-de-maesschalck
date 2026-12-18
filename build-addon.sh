#!/bin/bash
# =============================================================================
# build-addon.sh -- ROLE: DEVELOPER.
#
# Builds the developer's UKI add-on, svsm-dev.addon.efi: a small EFI file whose
# only content is a kernel command line
#
#     svsm.sysext_roothash=<dm-verity root hash of the developer's sysext>
#     svsm.kbs_url=<the developer's KBS, which releases the LUKS key of the extensions disk>
#     svsm.verifier_url=<the Keylime verifier the agent attests to (https)>
#     svsm.registrar=<the Keylime registrar, host:port>
#     svsm.evidence_url=<where the guest fetches the verifier's nonce and uploads the SVSM evidence>
#
# systemd-stub appends it to the vendor UKI's command line and measures it:
# the text into PCR 12, the file itself into PCR 4. The vendor image's
# merge-extensions.sh (the first two parameters) and configure-verifier.sh (the last three) read them from
# /proc/cmdline; merge-extensions.sh merges ONLY a
# sysext that matches the measured root hash (no fallback to anything stored on
# the extensions disk). So the developer's pin is covered by the vTPM quote.
#
# It then PREDICTS the two PCR values the guest will show, from the files alone
# (nothing is booted), and writes them to addon-reference.json:
#
#   PCR 12 = extend(0^32, sha256(UTF-16LE(cmdline + NUL)))         per add-on, in load order   (E25)
#   PCR 4  = extend over  sha256("Calling EFI Application from Boot Option"), sha256(00000000),
#            Authenticode(UKI), Authenticode(add-on)..., Authenticode(UKI .linux section)        (E6)
#            (Authenticode = the PE hash firmware uses, not sha256sum of the file)
# Both formulas were checked against a booted guest on 2026-10-31 (PCR 12 `432d0b21...`, PCR 4 `c0f3e36d...`).
#
#   INPUTS    myext.roothash (build-sysext.sh pack), the vendor UKI (build-image.sh),
#             authenticode.py (next to this script; the E6 helper)
#   OUTPUTS   addons/svsm-dev.addon.efi, addon-reference.json (in WORKDIR)
#
# The add-on is rebuilt only when it is missing or its embedded command line
# differs from the wanted one (FORCE=1 rebuilds anyway), so a rerun after a
# new vendor build only refreshes the PCR 4 prediction.
#
# Order of the build:  build-sysext.sh -> build-image.sh -> build-addon.sh -> assemble-esp.sh
# Whatever is in addons/ is predicted in file-name order (the stub's load order is believed to be the
# same; with more than one add-on that is untested).
#
# Usage:   build-addon.sh
# Settings (environment): KBS_URL (default http://10.0.2.2:8767: the host's kbs.py as seen from the guest
#   over slirp), VERIFIER_URL (default https://$(hostname):8881: the name must be in the verifier's
#   certificate), REGISTRAR (default 10.0.2.2:8890), EVIDENCE_URL (default http://10.0.2.2:8765: the file
#   server of gate-enroll.sh), ADDON_DIR, AUTHENTICODE_PY, FORCE=1
# =============================================================================
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
. "$SCRIPT_DIR/common.sh"

ADDON_DIR="${ADDON_DIR:-$WORKDIR/addons}"
ADDON="$ADDON_DIR/svsm-dev.addon.efi"
KBS_URL="${KBS_URL:-http://10.0.2.2:8767}"
VERIFIER_URL="${VERIFIER_URL:-https://$(hostname):8881}"   # the name must be in the verifier certificate's subjectAltName
REGISTRAR="${REGISTRAR:-10.0.2.2:8890}"                    # QEMU's slirp maps 10.0.2.2 to the host's 127.0.0.1
EVIDENCE_URL="${EVIDENCE_URL:-http://10.0.2.2:8765}"       # where gate-enroll.sh serves the nonce
REF_JSON="$WORKDIR/addon-reference.json"

find_authenticode() {
    local c
    for c in "${AUTHENTICODE_PY:-}" "$SCRIPT_DIR/authenticode.py" "$SVSM_TEST/e6/authenticode.py" \
             "$SVSM_TEST/svsm-check/authenticode.py"; do
        if [[ -n "$c" && -f "$c" ]]; then echo "$c"; return; fi
    done
}

# The command line text embedded in an add-on (its .cmdline section).
addon_cmdline() {
    python3 -I - "$AUTH" "$1" <<'PY'
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(sys.argv[1])))
from authenticode import section
print(section(open(sys.argv[2], "rb").read(), b".cmdline").rstrip(b"\0\n").decode("utf-8"))
PY
}

build_addon() {
    log "UKI add-on: sysext root hash + KBS URL + verifier, registrar and evidence URL"
    [[ -s "$WORKDIR/$EXT_NAME.roothash" ]] || die "no $WORKDIR/$EXT_NAME.roothash; run $SCRIPT_DIR/build-sysext.sh pack first"
    ROOTHASH=$(cat "$WORKDIR/$EXT_NAME.roothash")
    [[ "$ROOTHASH" =~ ^[0-9a-f]{64}$ ]] || die "$EXT_NAME.roothash does not hold 64 lowercase hex digits: '$ROOTHASH'"
    [[ "$KBS_URL" =~ ^https?://[^[:space:]]+$ ]] || die "KBS_URL must be an http(s) URL, got '$KBS_URL'"
    # The same patterns as the guest's configure-verifier.sh (a value it would refuse must not get into the add-on)
    local hostre='[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?' re
    re="^https://($hostre):([0-9]{1,5})\$"
    [[ "$VERIFIER_URL" =~ $re ]] && (( 10#${BASH_REMATCH[3]} >= 1 && 10#${BASH_REMATCH[3]} <= 65535 )) \
        || die "VERIFIER_URL must be https://host:port, got '$VERIFIER_URL'"
    re="^($hostre):([0-9]{1,5})\$"
    [[ "$REGISTRAR" =~ $re ]] && (( 10#${BASH_REMATCH[3]} >= 1 && 10#${BASH_REMATCH[3]} <= 65535 )) \
        || die "REGISTRAR must be host:port, got '$REGISTRAR'"
    re="^https?://$hostre(:[0-9]{1,5})?(/[A-Za-z0-9._~/-]*)?\$"
    [[ "$EVIDENCE_URL" =~ $re ]] || die "EVIDENCE_URL must be http(s)://host[:port][/path], got '$EVIDENCE_URL'"
    CMDLINE="svsm.sysext_roothash=$ROOTHASH svsm.kbs_url=$KBS_URL svsm.verifier_url=$VERIFIER_URL svsm.registrar=$REGISTRAR svsm.evidence_url=$EVIDENCE_URL"
    echo "sysext root hash: $ROOTHASH"
    echo "KBS URL:          $KBS_URL"
    echo "verifier URL:     $VERIFIER_URL"
    echo "registrar:        $REGISTRAR"
    echo "evidence URL:     $EVIDENCE_URL"
    mkdir -p "$ADDON_DIR"
    if [[ "$FORCE" == 1 || ! -f "$ADDON" ]] || [[ "$(addon_cmdline "$ADDON" 2>/dev/null || true)" != "$CMDLINE" ]]; then
        ukify build --cmdline="$CMDLINE" --output="$ADDON"
        [[ "$(addon_cmdline "$ADDON")" == "$CMDLINE" ]] || die "the built add-on does not carry the wanted command line"
        echo "Built $ADDON"
    else
        echo "Using existing $ADDON (its command line is the wanted one)"
    fi
}

predict() {
    [[ -f "$UKI_EFI" ]] || die "no $UKI_EFI; run $SCRIPT_DIR/build-image.sh first (PCR 4 depends on the vendor UKI)"
    python3 -I - "$AUTH" "$UKI_EFI" "$ADDON_DIR" "$REF_JSON" "$ROOTHASH" "$KBS_URL" "$VERIFIER_URL" "$REGISTRAR" "$EVIDENCE_URL" <<'PY'
import datetime, glob, hashlib, json, os, sys
auth, uki, addon_dir, out, roothash, kbs_url, verifier_url, registrar, evidence_url = sys.argv[1:10]
sys.path.insert(0, os.path.dirname(os.path.abspath(auth)))
from authenticode import authenticode_sha256, section

def sha(b): return hashlib.sha256(b).digest()
def extend(pcr, digest): return sha(pcr + digest)

uki_data = open(uki, "rb").read()
addons = sorted(glob.glob(os.path.join(addon_dir, "*.addon.efi")))
if not addons:
    sys.exit("no add-on in %s" % addon_dir)
if len(addons) > 1:
    print("NOTE: %d add-ons; the load order (assumed: file-name order) is untested" % len(addons), file=sys.stderr)

# PCR 12: one event per add-on command line, UTF-16LE with the terminating NUL
pcr12 = bytes(32)
entries = []
for a in addons:
    data = open(a, "rb").read()
    cmd = section(data, b".cmdline").rstrip(b"\0\n").decode("utf-8")
    pcr12 = extend(pcr12, sha((cmd + "\0").encode("utf-16-le")))
    entries.append({"file": os.path.basename(a), "file_sha256": hashlib.sha256(data).hexdigest(),
                    "authenticode_sha256": authenticode_sha256(data), "cmdline": cmd})

# PCR 4: two firmware constants, UKI, add-ons, then the kernel (the UKI's .linux section)
ev = [sha(b"Calling EFI Application from Boot Option"), sha(bytes(4)),
      bytes.fromhex(authenticode_sha256(uki_data))]
ev += [bytes.fromhex(e["authenticode_sha256"]) for e in entries]
kernel_ah = authenticode_sha256(section(uki_data, b".linux"))
ev.append(bytes.fromhex(kernel_ah))
pcr4 = bytes(32)
for d in ev:
    pcr4 = extend(pcr4, d)

ref = {
    "built_utc": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "sysext_roothash": roothash,
    "kbs_url": kbs_url,
    "verifier_url": verifier_url,
    "registrar": registrar,
    "evidence_url": evidence_url,
    "uki": {"file": os.path.basename(uki), "authenticode_sha256": authenticode_sha256(uki_data),
            "kernel_authenticode_sha256": kernel_ah},
    "addons_in_load_order": entries,
    "pcr4": pcr4.hex(),
    "pcr12": pcr12.hex(),
    "tpm_policy_additions": {"4": [pcr4.hex()], "12": [pcr12.hex()]},
}
tmp = out + ".tmp"
with open(tmp, "w") as f:
    json.dump(ref, f, indent=2); f.write("\n")
os.replace(tmp, out)

print("UKI           %s  Authenticode %s" % (os.path.basename(uki), ref["uki"]["authenticode_sha256"]))
for e in entries:
    print("add-on        %s  Authenticode %s" % (e["file"], e["authenticode_sha256"]))
    print("  cmdline     %s" % e["cmdline"])
print("kernel        UKI .linux   Authenticode %s" % kernel_ah)
print()
print("expected PCR 12  %s" % pcr12.hex())
print("expected PCR 4   %s   (this UKI + these add-ons)" % pcr4.hex())
print("written to       %s" % out)
PY
    echo
    echo "Keylime policy for the gate: PCR 0 (platform), PCR 4 and PCR 12 from $REF_JSON"
    echo "(update verifier/policy.json: overview/runbook.md, step 'policy from the add-on'); the guest must show the same values."
}

enter_workdir
check_tools ukify python3
AUTH=$(find_authenticode)
[[ -n "$AUTH" ]] || die "authenticode.py not found (put it next to the scripts, or set AUTHENTICODE_PY=/path/to/authenticode.py)"
build_addon
predict
echo
echo "Next: $SCRIPT_DIR/assemble-esp.sh (the ESP is rebuilt when the UKI or the add-on is newer)"
