#!/usr/bin/env python3
"""Build a fully synthetic AMD-like chain + SVSM evidence to test svsm_ek_check.py.

gen_synthetic.py OUTDIR CASE   -> OUTDIR/{evidence/,certs/,reference.json,reg_data.sqlite,ek_tpm.b64}
Cases: good flip_manifest other_ek vmpl2 debug wrong_measurement wrong_nonce old_tcb
       tcb_lie other_chip fake_ark tamper_after_sign
"""
import base64, datetime, hashlib, json, os, sqlite3, struct, sys, uuid
from pathlib import Path
from cryptography import x509
from cryptography.x509.oid import NameOID
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, padding, rsa
from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature

out, case = Path(sys.argv[1]), sys.argv[2]
PSS = padding.PSS(mgf=padding.MGF1(hashes.SHA384()), salt_length=48)
now = datetime.datetime.now(datetime.timezone.utc)
MEAS = bytes.fromhex("9B132A548F4A634CA351D0C86EB8D63977719DA3454614199ABF6CCEBAE8719B5F9CD9656A5EB9125D340DEC5F21AC3D")
CHIP = bytes.fromhex("D33669B55329DDC4")
TCB = dict(fmc=1, bl=1, tee=1, snp=4, ucode=82)


def name(cn):
    return x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, cn)])


def cert(subject, pub, issuer, key, exts=(), ca=False):
    b = (x509.CertificateBuilder().subject_name(name(subject)).issuer_name(name(issuer))
         .public_key(pub).serial_number(x509.random_serial_number())
         .not_valid_before(now - datetime.timedelta(days=1)).not_valid_after(now + datetime.timedelta(days=365)))
    if ca:
        b = b.add_extension(x509.BasicConstraints(ca=True, path_length=None), critical=True)
    for oid, val in exts:
        b = b.add_extension(x509.UnrecognizedExtension(x509.ObjectIdentifier(oid), val), critical=False)
    return b.sign(key, hashes.SHA384(), rsa_padding=PSS)


def dint(v):
    return bytes([2, 1, v]) if v < 0x80 else bytes([2, 2, 0, v])


# keys and chain (cached in a shared dir so all cases use the same "AMD")
keydir = out.parent / "_keys"
keydir.mkdir(parents=True, exist_ok=True)
def key(n, mk):
    p = keydir / f"{n}.pem"
    if not p.exists():
        p.write_bytes(mk().private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                         serialization.NoEncryption()))
    return serialization.load_pem_private_key(p.read_bytes(), None)

ark_k = key("ark", lambda: rsa.generate_private_key(65537, 2048))
ask_k = key("ask", lambda: rsa.generate_private_key(65537, 2048))
vcek_k = key("vcek", lambda: ec.generate_private_key(ec.SECP384R1()))
if case == "fake_ark":                       # attacker builds a whole chain of his own
    ark_k = rsa.generate_private_key(65537, 2048)
    ask_k = rsa.generate_private_key(65537, 2048)

A = "1.3.6.1.4.1.3704.1."
vcek_tcb = dict(TCB)
if case == "old_tcb":
    vcek_tcb["snp"] = 3                      # consistent but below the minimum
exts = [(A + "3.1", dint(vcek_tcb["bl"])), (A + "3.2", dint(vcek_tcb["tee"])), (A + "3.3", dint(vcek_tcb["snp"])),
        (A + "3.5", dint(0)), (A + "3.6", dint(0)), (A + "3.7", dint(0)),
        (A + "3.8", dint(vcek_tcb["ucode"])), (A + "3.9", dint(vcek_tcb["fmc"])), (A + "4", CHIP)]
ark = cert("ARK-Turin", ark_k.public_key(), "ARK-Turin", ark_k, ca=True)
ask = cert("SEV-Turin", ask_k.public_key(), "ARK-Turin", ark_k, ca=True)
vcek = cert("SEV-VCEK", vcek_k.public_key(), "SEV-Turin", ask_k, exts)

# the pin always refers to the *real* synthetic ARK
real_ark = cert("ARK-Turin", key("ark", None).public_key(), "ARK-Turin", key("ark", None), ca=True) \
    if case == "fake_ark" else ark
pin = real_ark.fingerprint(hashes.SHA256()).hex(":").upper()

# manifest: COCONUT GUID table with vTPM + UEFI entries
ek_path = keydir / "ek.tpmt"
if not ek_path.exists():
    ek_path.write_bytes(bytes.fromhex("0001000b000300b20020") + os.urandom(304))   # 314 bytes, EK-like header
ek = ek_path.read_bytes()
uefi = struct.pack("<II", 0, 0)
data_off = 24 + 24 * 2
man = bytearray(uuid.UUID("63849ebb-3d92-4670-a1ff-58f9c94b87bb").bytes_le)
man += struct.pack("<II", data_off + len(ek) + len(uefi), 2)
man += uuid.UUID("c476f1eb-0123-45a5-9641-b4e7dde5bfe3").bytes_le + struct.pack("<II", data_off, len(ek))
man += uuid.UUID("a4453a59-9e1b-4787-a033-1986d6adbe55").bytes_le + struct.pack("<II", data_off + len(ek), len(uefi))
man += ek + uefi
man = bytes(man)

nonce = os.urandom(64)
rep_tcb = dict(TCB)
if case == "old_tcb":
    rep_tcb["snp"] = 3
if case == "tcb_lie":
    rep_tcb["snp"] = 5                       # report claims newer firmware than its VCEK
rep = bytearray(0x4A0)
struct.pack_into("<I", rep, 0x00, 5)
policy = 0x30000 | (1 << 19 if case == "debug" else 0)
struct.pack_into("<Q", rep, 0x08, policy)
struct.pack_into("<I", rep, 0x30, 2 if case == "vmpl2" else 0)
struct.pack_into("<I", rep, 0x34, 1)
rep[0x50:0x90] = hashlib.sha512(nonce + man).digest()
rep[0x90:0xC0] = bytes(48) if case == "wrong_measurement" else MEAS
rep[0x180:0x188] = bytes([rep_tcb["fmc"], rep_tcb["bl"], rep_tcb["tee"], rep_tcb["snp"], 0, 0, 0, rep_tcb["ucode"]])
rep[0x188:0x18B] = bytes([0x1A, 2, 1])
rep[0x1A0:0x1A8] = bytes.fromhex("D43669B55329DDC4") if case == "other_chip" else CHIP
r, s = decode_dss_signature(vcek_k.sign(bytes(rep[:0x2A0]), ec.ECDSA(hashes.SHA384())))
rep[0x2A0:0x2A0 + 72] = r.to_bytes(72, "little")
rep[0x2E8:0x2E8 + 72] = s.to_bytes(72, "little")
if case == "tamper_after_sign":
    struct.pack_into("<I", rep, 0x30, 2)     # VMPL changed after signing
if case == "flip_manifest":
    man = man[:-1] + bytes([man[-1] ^ 1])
if case == "wrong_nonce":
    nonce = os.urandom(64)                   # verifier's nonce differs from the one in the report

ev, ce = out / "evidence", out / "certs"
ev.mkdir(parents=True, exist_ok=True)
ce.mkdir(parents=True, exist_ok=True)
(ev / "report.bin").write_bytes(rep)
(ev / "manifest.bin").write_bytes(man)
(ev / "nonce.bin").write_bytes(nonce)
for n, c in (("ark", ark), ("ask", ask), ("vcek", vcek)):
    (ce / f"{n}.pem").write_bytes(c.public_bytes(serialization.Encoding.PEM))

ek_reg = os.urandom(314) if case == "other_ek" else ek
b64 = base64.b64encode(len(ek_reg).to_bytes(2, "big") + ek_reg).decode()
(out / "ek_tpm.b64").write_text(b64 + "\n")
db = out / "reg_data.sqlite"
db.unlink(missing_ok=True)
con = sqlite3.connect(db)
con.execute("CREATE TABLE registrarmain (agent_id TEXT PRIMARY KEY, ek_tpm TEXT)")
con.execute("INSERT INTO registrarmain VALUES (?, ?)", ("d432fbb3-d2f1-4a97-9ef7-75bd81c00000", b64))
con.commit()
(out / "reference.json").write_text(json.dumps({
    "ark_sha256": pin, "measurements": [MEAS.hex()],
    "min_tcb": {"fmc": 1, "bl": 1, "tee": 1, "snp": 4, "ucode": 82},
    "allow_debug": False, "allow_migration_agent": False}, indent=2))
