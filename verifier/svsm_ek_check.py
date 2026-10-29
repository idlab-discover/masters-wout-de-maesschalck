#!/usr/bin/env python3
"""svsm_ek_check.py -- is this vTPM EK vouched for by a genuine AMD SEV-SNP chip, via the SVSM?

Off-guest verifier for COCONUT-SVSM vTPM evidence (thesis, Wout De Maesschalck, 2026).
It answers one question: "may Keylime (or anyone) trust the TPM whose EK is X?"
by checking the chain

    pinned AMD ARK -> ASK -> VCEK -> SVSM attestation report (VMPL 0)
        -> REPORT_DATA = SHA-512(nonce || manifest) -> vTPM entry in manifest == EK X

Usage (host, with the Keylime venv's python, which has `cryptography`):
    python -I svsm_ek_check.py --evidence DIR --certs DIR --reference reference.json \
        (--ek-tpm-b64 FILE | --registrar-db reg_data.sqlite --agent-id UUID) [--fetch] [--json OUT]

DIR (evidence) must contain: report.bin (outblob), manifest.bin (manifestblob),
nonce.bin (the 64-byte inblob the VERIFIER chose). --certs holds ark.pem, ask.pem,
vcek.pem; with --fetch, missing ones are downloaded from AMD KDS and cached there.

Exit code 0 = all checks passed, 1 = at least one failed, 2 = usage/input error.

Every check is explained in attestation/e8-amd-chain.md and keylime-svsm-vtpm.md §4.
Offsets: AMD SEV-SNP ABI spec 56860 (report v3+), cross-checked in virtee `sev` 7.1.0.
"""
import argparse
import base64
import datetime
import hashlib
import json
import sqlite3
import struct
import sys
import urllib.request
import uuid
from pathlib import Path

from cryptography import x509
from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, padding, rsa
from cryptography.hazmat.primitives.asymmetric.utils import encode_dss_signature

# --- constants ---------------------------------------------------------------
KDS = "https://kdsintf.amd.com/vcek/v1/Turin"
AMD_OID = "1.3.6.1.4.1.3704.1."
VCEK_EXT = {AMD_OID + "3.1": "blSPL", AMD_OID + "3.2": "teeSPL", AMD_OID + "3.3": "snpSPL",
            AMD_OID + "3.5": "spl5", AMD_OID + "3.6": "spl6", AMD_OID + "3.7": "spl7",
            AMD_OID + "3.8": "ucodeSPL", AMD_OID + "3.9": "fmcSPL", AMD_OID + "4": "hwID"}
MANIFEST_GUID = uuid.UUID("63849ebb-3d92-4670-a1ff-58f9c94b87bb")   # COCONUT services table
VTPM_GUID = uuid.UUID("c476f1eb-0123-45a5-9641-b4e7dde5bfe3")       # vTPM: EK TPMT_PUBLIC
UEFI_MM_GUID = uuid.UUID("a4453a59-9e1b-4787-a033-1986d6adbe55")    # UEFI variable store
POLICY_DEBUG_BIT = 19          # guest policy: debugging allowed
POLICY_MIGRATE_MA_BIT = 18     # guest policy: migration agent allowed


class Result:
    """Collects check outcomes; every check prints one line, OK or FAIL, with the why."""

    def __init__(self):
        self.items = []

    def add(self, name, ok, detail):
        self.items.append({"check": name, "ok": bool(ok), "detail": detail})
        print(f"{'OK  ' if ok else 'FAIL'} {name:28} {detail}")
        return ok

    @property
    def ok(self):
        return all(i["ok"] for i in self.items)


# --- report parsing ------------------------------------------------------------
def parse_report(rep: bytes) -> dict:
    if len(rep) != 0x4A0:
        raise ValueError(f"report is {len(rep)} bytes, expected 0x4A0 (1184)")
    tcb = rep[0x180:0x188]
    return {
        "version": struct.unpack_from("<I", rep, 0x00)[0],
        "policy": struct.unpack_from("<Q", rep, 0x08)[0],
        "vmpl": struct.unpack_from("<I", rep, 0x30)[0],
        "sig_algo": struct.unpack_from("<I", rep, 0x34)[0],
        "report_data": rep[0x50:0x90],
        "measurement": rep[0x90:0xC0],
        "host_data": rep[0xC0:0xE0],
        # Turin REPORTED_TCB layout: fmc, bl, tee, snp, -, -, -, ucode
        "tcb": {"fmc": tcb[0], "bl": tcb[1], "tee": tcb[2], "snp": tcb[3],
                "spl5": tcb[4], "spl6": tcb[5], "spl7": tcb[6], "ucode": tcb[7]},
        "family": rep[0x188], "model": rep[0x189], "stepping": rep[0x18A],
        "chip_id": rep[0x1A0:0x1E0],
        "body": rep[:0x2A0],                       # what the AMD-SP signed
        # r and s: 72-byte little-endian integers (ABI spec, Signature table)
        "sig_r": int.from_bytes(rep[0x2A0:0x2A0 + 72], "little"),
        "sig_s": int.from_bytes(rep[0x2E8:0x2E8 + 72], "little"),
    }


# --- certificates ----------------------------------------------------------------
def load_cert(path: Path) -> x509.Certificate:
    data = path.read_bytes()
    return x509.load_pem_x509_certificate(data) if b"-----BEGIN" in data else x509.load_der_x509_certificate(data)


def fingerprint(cert: x509.Certificate) -> str:
    return cert.fingerprint(hashes.SHA256()).hex(":").upper()


def signed_by(cert: x509.Certificate, issuer: x509.Certificate) -> bool:
    """Verify cert's signature with issuer's public key. AMD's ARK/ASK use RSA-PSS
    (SHA-384, salt 48); the parameters are read from the certificate itself."""
    pub = issuer.public_key()
    try:
        if isinstance(pub, rsa.RSAPublicKey):
            pad = getattr(cert, "signature_algorithm_parameters", None)
            if pad is None:                                   # older `cryptography`
                pad = padding.PSS(mgf=padding.MGF1(hashes.SHA384()), salt_length=48)
            pub.verify(cert.signature, cert.tbs_certificate_bytes, pad, cert.signature_hash_algorithm)
        elif isinstance(pub, ec.EllipticCurvePublicKey):
            pub.verify(cert.signature, cert.tbs_certificate_bytes, ec.ECDSA(cert.signature_hash_algorithm))
        else:
            return False
        return cert.issuer == issuer.subject
    except InvalidSignature:
        return False


def valid_now(cert: x509.Certificate) -> bool:
    now = datetime.datetime.now(datetime.timezone.utc)
    nb = getattr(cert, "not_valid_before_utc", None) or cert.not_valid_before.replace(tzinfo=datetime.timezone.utc)
    na = getattr(cert, "not_valid_after_utc", None) or cert.not_valid_after.replace(tzinfo=datetime.timezone.utc)
    return nb <= now <= na


def der_int(raw: bytes) -> int:
    if raw[0] != 0x02:
        raise ValueError("not a DER INTEGER")
    return int.from_bytes(raw[2:2 + raw[1]], "big")


def vcek_extensions(vcek: x509.Certificate) -> dict:
    out = {}
    for ext in vcek.extensions:
        name = VCEK_EXT.get(ext.oid.dotted_string)
        if not name:
            continue
        raw = ext.value.value
        if name == "hwID":
            # Milan/Genoa: DER OCTET STRING (04 40 + 64 bytes); Turin: 8 raw bytes
            out[name] = raw[2:] if (len(raw) == 66 and raw[:2] == b"\x04\x40") else raw
        else:
            out[name] = der_int(raw)
    return out


def kds_vcek_url(r: dict) -> str:
    t = r["tcb"]
    return (f"{KDS}/{r['chip_id'][:8].hex()}?fmcSPL={t['fmc']:02d}&blSPL={t['bl']:02d}"
            f"&teeSPL={t['tee']:02d}&snpSPL={t['snp']:02d}&ucodeSPL={t['ucode']:02d}")


def fetch_certs(certs: Path, r: dict) -> None:
    """Download missing ARK/ASK/VCEK from AMD KDS into `certs` (a cache: KDS rate-limits,
    HTTP 429). Downloaded certs are NOT trusted because of where they came from: the ARK
    is checked against the pinned fingerprint, everything else against the ARK."""
    certs.mkdir(parents=True, exist_ok=True)
    if not (certs / "ark.pem").exists() or not (certs / "ask.pem").exists():
        pem = urllib.request.urlopen(f"{KDS}/cert_chain", timeout=30).read()
        for c in x509.load_pem_x509_certificates(pem):
            cn = c.subject.get_attributes_for_oid(x509.NameOID.COMMON_NAME)[0].value
            name = "ark.pem" if cn.startswith("ARK") else "ask.pem"
            (certs / name).write_bytes(c.public_bytes(serialization.Encoding.PEM))
    if not (certs / "vcek.pem").exists():
        der = urllib.request.urlopen(kds_vcek_url(r), timeout=30).read()
        (certs / "vcek.pem").write_bytes(
            x509.load_der_x509_certificate(der).public_bytes(serialization.Encoding.PEM))


# --- manifest -------------------------------------------------------------------
def parse_manifest(m: bytes) -> dict:
    """COCONUT GUID table (kernel/src/protocols/attest.rs, GuidTable::to_vec):
    16 B table GUID (LE) | u32 total length | u32 count | count x (16 B GUID, u32 off, u32 len) | data"""
    if len(m) < 24:
        raise ValueError("manifest shorter than its header")
    if uuid.UUID(bytes_le=m[:16]) != MANIFEST_GUID:
        raise ValueError(f"unknown table GUID {uuid.UUID(bytes_le=m[:16])}")
    total, count = struct.unpack_from("<II", m, 16)
    if total != len(m):
        raise ValueError(f"length field says {total}, buffer is {len(m)} bytes")
    if 24 + 24 * count > len(m):
        raise ValueError("entry headers run past the end")
    entries = {}
    for i in range(count):
        g, off, ln = struct.unpack_from("<16sII", m, 24 + 24 * i)
        guid = uuid.UUID(bytes_le=g)
        if off < 24 + 24 * count or off + ln > len(m):
            raise ValueError(f"entry {guid} points outside the data area")
        if guid in entries:
            raise ValueError(f"entry {guid} appears twice")
        entries[guid] = m[off:off + ln]
    return entries


# --- the EK Keylime uses -----------------------------------------------------------
def keylime_ek(args) -> bytes:
    """Returns the EK as TPMT_PUBLIC (TPM2B_PUBLIC minus its 2-byte size prefix)."""
    if args.ek_tpm_b64:
        b64 = Path(args.ek_tpm_b64).read_text().strip()
    else:
        con = sqlite3.connect(f"file:{args.registrar_db}?mode=ro", uri=True)
        row = con.execute("SELECT ek_tpm FROM registrarmain WHERE agent_id = ?", (args.agent_id,)).fetchone()
        if not row:
            raise ValueError(f"agent {args.agent_id} not in the registrar DB")
        b64 = row[0]
    tpm2b = base64.b64decode(b64)
    size = int.from_bytes(tpm2b[:2], "big")
    if size != len(tpm2b) - 2:
        raise ValueError(f"TPM2B size prefix {size} != {len(tpm2b) - 2} bytes that follow")
    return tpm2b[2:]


# --- main --------------------------------------------------------------------------
def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--evidence", required=True, type=Path)
    ap.add_argument("--certs", required=True, type=Path)
    ap.add_argument("--reference", required=True, type=Path)
    src = ap.add_mutually_exclusive_group(required=True)
    src.add_argument("--ek-tpm-b64", help="file with Keylime's ek_tpm (base64 TPM2B_PUBLIC)")
    src.add_argument("--registrar-db", help="Keylime registrar SQLite DB (reg_data.sqlite)")
    ap.add_argument("--agent-id", help="agent UUID (with --registrar-db)")
    ap.add_argument("--fetch", action="store_true", help="download missing certs from AMD KDS")
    ap.add_argument("--json", type=Path, help="also write the results as JSON")
    args = ap.parse_args()
    if args.registrar_db and not args.agent_id:
        ap.error("--registrar-db needs --agent-id")

    try:
        ref = json.loads(args.reference.read_text())
        rep = (args.evidence / "report.bin").read_bytes()
        manifest = (args.evidence / "manifest.bin").read_bytes()
        nonce = (args.evidence / "nonce.bin").read_bytes()
        r = parse_report(rep)
        if args.fetch:
            fetch_certs(args.certs, r)
        ark, ask, vcek = (load_cert(args.certs / n) for n in ("ark.pem", "ask.pem", "vcek.pem"))
    except (OSError, ValueError, json.JSONDecodeError) as e:
        print(f"input error: {e}", file=sys.stderr)
        return 2

    res = Result()
    print("-- 1. AMD certificate chain")
    pin = ref["ark_sha256"].upper()
    res.add("ARK pinned", fingerprint(ark) == pin, f"{fingerprint(ark)[:23]}… (reference.json ark_sha256)")
    res.add("ARK self-signed", signed_by(ark, ark), ark.subject.rfc4514_string().split(",")[0])
    res.add("ASK signed by ARK", signed_by(ask, ark), ask.subject.rfc4514_string().split(",")[0])
    res.add("VCEK signed by ASK", signed_by(vcek, ask), vcek.subject.rfc4514_string().split(",")[0])
    res.add("certificates in validity", all(valid_now(c) for c in (ark, ask, vcek)), "notBefore <= now <= notAfter")

    print("-- 2. VCEK issued for this chip and this TCB")
    ext = vcek_extensions(vcek)
    t = r["tcb"]
    pairs = [("fmcSPL", "fmc"), ("blSPL", "bl"), ("teeSPL", "tee"), ("snpSPL", "snp"),
             ("spl5", "spl5"), ("spl6", "spl6"), ("spl7", "spl7"), ("ucodeSPL", "ucode")]
    bad = [f"{e}: cert {ext.get(e)} vs report {t[k]}" for e, k in pairs
           if (e in ext or not e.startswith("spl")) and ext.get(e) != t[k]]
    res.add("VCEK TCB == reported TCB", not bad, "; ".join(bad) or
            f"fmc={t['fmc']} bl={t['bl']} tee={t['tee']} snp={t['snp']} ucode={t['ucode']}")
    hw = ext.get("hwID", b"")
    cid = r["chip_id"]
    res.add("VCEK hwID == chip ID", bool(hw) and cid[:len(hw)] == hw and not any(cid[len(hw):]),
            f"report {cid.rstrip(bytes(1)).hex()} / cert {hw.hex()}")

    print("-- 3. report signature")
    sig_ok = False
    try:
        vcek.public_key().verify(encode_dss_signature(r["sig_r"], r["sig_s"]), r["body"], ec.ECDSA(hashes.SHA384()))
        sig_ok = True
    except (InvalidSignature, ValueError, AttributeError):
        pass
    res.add("report signed by VCEK", sig_ok, "ECDSA P-384 / SHA-384 over bytes 0x000-0x29F")

    print("-- 4. what the hardware vouches for (reference values)")
    res.add("report version >= 3", r["version"] >= 3, f"version {r['version']} (Turin needs v3+)")
    res.add("signature algorithm", r["sig_algo"] == 1, f"{r['sig_algo']} (1 = ECDSA P-384 SHA-384)")
    res.add("VMPL == 0 (made by the SVSM)", r["vmpl"] == 0, f"VMPL {r['vmpl']}")
    dbg = bool(r["policy"] >> POLICY_DEBUG_BIT & 1)
    res.add("policy: debug off", not dbg or ref.get("allow_debug", False), f"policy 0x{r['policy']:X}")
    ma = bool(r["policy"] >> POLICY_MIGRATE_MA_BIT & 1)
    res.add("policy: no migration agent", not ma or ref.get("allow_migration_agent", False), f"MIGRATE_MA={int(ma)}")
    allowed = [m.lower().replace(" ", "") for m in ref["measurements"]]
    res.add("measurement allowed", r["measurement"].hex() in allowed, r["measurement"].hex()[:24] + "…")
    mins = ref.get("min_tcb", {})
    low = [f"{k} {t[k]} < {v}" for k, v in mins.items() if t[k] < v]
    res.add("TCB >= minimum", not low, "; ".join(low) or ", ".join(f"{k}>={v}" for k, v in mins.items()))
    if ref.get("chip_ids"):
        res.add("chip ID allow-listed", cid[:8].hex() in [c.lower() for c in ref["chip_ids"]], cid[:8].hex())

    print("-- 5. freshness and binding of the manifest")
    res.add("nonce is 64 bytes", len(nonce) == 64, f"{len(nonce)} bytes (chosen by the verifier)")
    expect = hashlib.sha512(nonce + manifest).digest()
    res.add("REPORT_DATA == sha512(n||m)", r["report_data"] == expect,
            "binds this manifest to this report, and the report to our nonce")

    print("-- 6. the vTPM EK in the manifest")
    try:
        entries = parse_manifest(manifest)
        res.add("manifest well-formed", True, f"{len(entries)} entries: " +
                ", ".join("vTPM" if g == VTPM_GUID else "UEFI vars" if g == UEFI_MM_GUID else str(g)
                          for g in entries))
    except ValueError as e:
        entries = {}
        res.add("manifest well-formed", False, str(e))
    ek_m = entries.get(VTPM_GUID)
    res.add("vTPM entry present", ek_m is not None, f"{len(ek_m)} bytes" if ek_m else "missing")
    if UEFI_MM_GUID in entries and len(entries[UEFI_MM_GUID]) == 8:
        ver, flags = struct.unpack("<II", entries[UEFI_MM_GUID])
        print(f"     (info) UEFI var store: version {ver}, persistent={flags & 1}, "
              f"secure boot={flags >> 1 & 1}, db update={flags >> 2 & 1}")

    print("-- 7. the link to Keylime")
    try:
        ek_k = keylime_ek(args)
        same = ek_m is not None and ek_m == ek_k
        res.add("manifest EK == Keylime's EK", same,
                f"sha256 {hashlib.sha256(ek_k).hexdigest()[:16]}… ({len(ek_k)} bytes)")
    except (OSError, ValueError, sqlite3.Error) as e:
        res.add("manifest EK == Keylime's EK", False, str(e))

    print("==", "PASS: this EK belongs to a vTPM in an SVSM on a genuine AMD chip"
          if res.ok else "FAIL: do not trust this EK")
    if args.json:
        args.json.write_text(json.dumps({"pass": res.ok, "checks": res.items,
                                         "measurement": r["measurement"].hex(),
                                         "chip_id": cid[:8].hex(), "tcb": t}, indent=2))
    return 0 if res.ok else 1


if __name__ == "__main__":
    sys.exit(main())
