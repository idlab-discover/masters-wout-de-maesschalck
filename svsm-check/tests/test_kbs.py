#!/usr/bin/env python3
"""test_kbs.py: offline tests of kbs.py and kbs-get-key.sh on synthetic data.

Runs the real kbs.py and svsm_ek_check.py against a synthetic AMD chain and SVSM reports (gen_synthetic.py), a fake
Keylime verifier over mutual TLS whose answer each case sets, a fake guest in Python, and once the real
kbs-get-key.sh with a stubbed configfs-tsm. Not covered: the real SVSM, Keylime, slirp and the guest's openssl.

Usage:  python3 -I svsm-check/tests/test_kbs.py      (needs `cryptography`, e.g. the Keylime venv's python)
"""
import base64, datetime, gzip, hashlib, http.server, io, json, os, socket, sqlite3, ssl, struct
import subprocess, sys, tarfile, tempfile, threading, time, urllib.error, urllib.request, uuid
from pathlib import Path
from cryptography import x509
from cryptography.x509.oid import NameOID
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, padding, rsa
from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature

HERE = Path(__file__).resolve().parent.parent
PY = sys.executable
UUID = "d432fbb3-d2f1-4a97-9ef7-75bd81c00000"
PCR = {"0": "489926ff54b7af4d7be653aaf39a5c769c0827fdda95f4cf3d0a2e6f615bf61d",
       "4": "a6dc2fce8d3b4a4f43ee1a32558fe603f9f3da2c8f760b48fc33479965c966a4",
       "12": "432d0b21da077076eded1bdcb3774fac7468d97a2b8cd7e49dc0b61e33356f5d"}
GOOD_POLICY = json.dumps({**{k: [v] for k, v in PCR.items()}, "mask": "0x1011"})

T = Path(tempfile.mkdtemp(prefix="kbs-test-"))
NOPROXY = urllib.request.build_opener(urllib.request.ProxyHandler({}))
os.environ["NO_PROXY"] = os.environ["no_proxy"] = "127.0.0.1,localhost"


def free_port():
    s = socket.socket(); s.bind(("127.0.0.1", 0)); p = s.getsockname()[1]; s.close(); return p


# --- synthetic AMD + registrar ---------------------------------------------------------
subprocess.run([PY, "-I", str(Path(__file__).resolve().parent / "gen_synthetic.py"), str(T / "gs"), "good"], check=True)
GS = T / "gs"
VCEK = serialization.load_pem_private_key((T / "_keys" / "vcek.pem").read_bytes(), None)
TEMPLATE = (GS / "evidence" / "report.bin").read_bytes()
MANIFEST = (GS / "evidence" / "manifest.bin").read_bytes()
con = sqlite3.connect(GS / "reg_data.sqlite")
con.execute("ALTER TABLE registrarmain ADD COLUMN active INTEGER DEFAULT 1")
con.commit(); con.close()


def set_active(v):
    c = sqlite3.connect(GS / "reg_data.sqlite"); c.execute("UPDATE registrarmain SET active=?", (v,)); c.commit(); c.close()


def other_ek_manifest():
    """A genuine-looking manifest of ANOTHER vTPM (the attacker's own SVSM VM)."""
    m = bytearray(MANIFEST)
    off = 24 + 24 * 2
    m[off + 10:off + 314] = os.urandom(304)
    return bytes(m)


def report(inblob, manifest=MANIFEST, vmpl=0):
    rep = bytearray(TEMPLATE)
    struct.pack_into("<I", rep, 0x30, vmpl)
    rep[0x50:0x90] = hashlib.sha512(inblob + manifest).digest()
    r, s = decode_dss_signature(VCEK.sign(bytes(rep[:0x2A0]), ec.ECDSA(hashes.SHA384())))
    rep[0x2A0:0x2A0 + 72] = r.to_bytes(72, "little")
    rep[0x2E8:0x2E8 + 72] = s.to_bytes(72, "little")
    return bytes(rep)


# --- TLS material for the fake Keylime verifier -------------------------------------------
def mkcert(cn, pub, issuer_name, issuer_key, ca=False, san=None):
    now = datetime.datetime.now(datetime.timezone.utc)
    b = (x509.CertificateBuilder().subject_name(x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, cn)]))
         .issuer_name(issuer_name).public_key(pub).serial_number(x509.random_serial_number())
         .not_valid_before(now - datetime.timedelta(days=1)).not_valid_after(now + datetime.timedelta(days=30))
         .add_extension(x509.BasicConstraints(ca=ca, path_length=None), critical=True))
    if san:
        b = b.add_extension(x509.SubjectAlternativeName(san), critical=False)
    return b.sign(issuer_key, hashes.SHA256())


def pem_key(k):
    return k.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.TraditionalOpenSSL,
                           serialization.NoEncryption())


tls = T / "cv_ca"; tls.mkdir()
ca_k = ec.generate_private_key(ec.SECP256R1())
ca = mkcert("Keylime CA", ca_k.public_key(), x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "Keylime CA")]), ca_k, ca=True)
srv_k = ec.generate_private_key(ec.SECP256R1())
srv = mkcert("server", srv_k.public_key(), ca.subject, ca_k,
             san=[x509.DNSName("localhost"), x509.IPAddress(__import__("ipaddress").ip_address("127.0.0.1"))])
cli_k = ec.generate_private_key(ec.SECP256R1())
cli = mkcert("client", cli_k.public_key(), ca.subject, ca_k)
for name, obj in (("cacert.crt", ca), ("server-cert.crt", srv), ("client-cert.crt", cli)):
    (tls / name).write_bytes(obj.public_bytes(serialization.Encoding.PEM))
(tls / "server-private.pem").write_bytes(pem_key(srv_k))
(tls / "client-private.pem").write_bytes(pem_key(cli_k))

KL = {"http": 200, "results": {}, "down": False, "seen_client_cert": None}


def kl_set(status="PASS", age=1, policy=GOOD_POLICY, http=200, down=False):
    KL.update(http=http, down=down, results={
        "operational_state": 3, "attestation_status": status, "attestation_count": 10,
        "last_successful_attestation": int(time.time() - age), "last_received_quote": int(time.time() - age),
        "tpm_policy": policy, "attestation_period": "2s", "maximum_attestation_interval": "10s"})


class KLHandler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass

    def do_GET(self):
        KL["seen_client_cert"] = self.connection.getpeercert()
        if KL["down"]:
            self.close_connection = True
            return
        if self.path != f"/v2.6/agents/{UUID}" or KL["http"] != 200:
            code = KL["http"] if KL["http"] != 200 else 404
            body = json.dumps({"code": code, "status": "agent not found", "results": {}}).encode()
        else:
            code, body = 200, json.dumps({"code": 200, "status": "Success", "results": KL["results"]}).encode()
        self.send_response(code); self.send_header("Content-Length", str(len(body))); self.end_headers()
        self.wfile.write(body)


kl_port = free_port()
kls = http.server.ThreadingHTTPServer(("127.0.0.1", kl_port), KLHandler)
sctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
sctx.load_cert_chain(tls / "server-cert.crt", tls / "server-private.pem")
sctx.load_verify_locations(tls / "cacert.crt")
sctx.verify_mode = ssl.CERT_REQUIRED                       # mutual TLS, like Keylime's verifier
kls.socket = sctx.wrap_socket(kls.socket, server_side=True)
threading.Thread(target=kls.serve_forever, daemon=True).start()

# --- the KBS ----------------------------------------------------------------------------------
SECRET = os.urandom(64)
(T / "test-luks.key").write_bytes(SECRET)
POLICY_FILE = T / "kbs-policy.json"
POLICY_FILE.write_text(json.dumps({"required_pcrs": {k: [v] for k, v in PCR.items()}, "max_age_seconds": 5,
                                   "key_file": str(T / "test-luks.key")}, indent=2))
kbs_port = free_port()
KBS = f"http://127.0.0.1:{kbs_port}"
kbs_log = open(T / "kbs.log", "w")
kbs = subprocess.Popen([PY, "-I", str(HERE / "kbs.py"), "--port", str(kbs_port), "--release-policy", str(POLICY_FILE),
                        "--checker", str(HERE / "svsm_ek_check.py"), "--reference", str(GS / "reference.json"),
                        "--certs", str(GS / "certs"), "--registrar-db", str(GS / "reg_data.sqlite"),
                        "--verifier-url", f"https://localhost:{kl_port}/v2.6", "--verifier-ca", str(tls / "cacert.crt"),
                        "--client-cert", str(tls / "client-cert.crt"), "--client-key", str(tls / "client-private.pem"),
                        "--runs-dir", str(T / "kbs-runs"), "--nonce-ttl", "3"], stdout=kbs_log, stderr=subprocess.STDOUT)
for _ in range(100):
    try:
        socket.create_connection(("127.0.0.1", kbs_port), 0.1).close(); break
    except OSError:
        time.sleep(0.05)
else:
    sys.exit("KBS did not start:\n" + (T / "kbs.log").read_text())


def challenge():
    return NOPROXY.open(f"{KBS}/kbs/v0/challenge", timeout=5).read()


def tgz(files: dict) -> bytes:
    b = io.BytesIO()
    with tarfile.open(fileobj=b, mode="w") as tf:
        for name, data in files.items():
            ti = tarfile.TarInfo(name); ti.size = len(data); tf.addfile(ti, io.BytesIO(data))
    return gzip.compress(b.getvalue())


def post(body: bytes):
    req = urllib.request.Request(f"{KBS}/kbs/v0/key", data=body, headers={"Content-Type": "application/gzip"})
    try:
        r = NOPROXY.open(req, timeout=30)
        return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()


def newkey(bits=3072):
    k = rsa.generate_private_key(65537, bits)
    return k, k.public_key().public_bytes(serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)


def guest(n=None, sk_pk=None, rep=None, manifest=MANIFEST, uuid_=UUID, extra=None, drop=None, vmpl=0):
    n = n if n is not None else challenge()
    sk, pk = sk_pk or newkey()
    rep = rep or report(hashlib.sha512(n + pk).digest(), manifest, vmpl)
    files = {"report.bin": rep, "manifest.bin": manifest, "pk.der": pk, "nonce.bin": n,
             "agent_uuid": (uuid_ + "\n").encode()}
    files.update(extra or {})
    for d in drop or ():
        files.pop(d)
    code, body = post(tgz(files))
    return code, body, sk


RESULTS = []


def case(name, code, body, want_code, want_text=None, sk=None):
    ok = code == want_code
    detail = body[:140].decode(errors="replace").strip() if code != 200 else f"{len(body)} bytes"
    if ok and want_text:
        ok = want_text in body.decode(errors="replace")
    if ok and code == 200:
        got = sk.decrypt(body, padding.OAEP(mgf=padding.MGF1(hashes.SHA256()), algorithm=hashes.SHA256(), label=None))
        ok = got == SECRET
        detail = "key decrypted with sk and equals the KBS's key file" if ok else "decrypted key differs!"
    RESULTS.append(ok)
    print(f"{'ok  ' if ok else 'FAIL'} {name:52} HTTP {code}  {detail}")


# --- the cases -------------------------------------------------------------------------------
kl_set()
c, b, sk = guest(); case("genuine guest, Keylime PASS, good policy", c, b, 200, sk=sk)
print(f"     (fake Keylime saw the KBS's client certificate: {bool(KL['seen_client_cert'])})")

n = challenge(); sk1, pk1 = newkey()
c, b, _ = guest(n=n, sk_pk=(sk1, pk1)); case("first use of a nonce", c, b, 200, sk=sk1)
c, b, _ = guest(n=n, sk_pk=(sk1, pk1)); case("same nonce again (replayed request)", c, b, 403, "unknown or already used nonce")
c, b, _ = guest(n=os.urandom(64)); case("nonce the KBS never issued", c, b, 403, "unknown or already used nonce")
n = challenge(); time.sleep(3.3)
c, b, _ = guest(n=n); case("expired nonce (ttl 3 s)", c, b, 403, "nonce expired")

# key swap: the report binds pk_a, the request carries pk_b (the host intercepts and substitutes its key)
n = challenge(); ska, pka = newkey(); skb, pkb = newkey()
c, b, _ = guest(n=n, sk_pk=(skb, pkb), rep=report(hashlib.sha512(n + pka).digest()))
case("key swap: report binds pk_a, request sends pk_b", c, b, 403, "REPORT_DATA")
# replay: a genuine report for an old nonce, sent with a fresh one
old = challenge(); skr, pkr = newkey(); old_rep = report(hashlib.sha512(old + pkr).digest())
c, b, _ = guest(sk_pk=(skr, pkr), rep=old_rep); case("old report with a fresh nonce", c, b, 403, "REPORT_DATA")
# the attacker's own (genuine) SVSM VM, claiming the genuine agent's UUID
c, b, _ = guest(manifest=other_ek_manifest()); case("attacker's own vTPM + genuine agent's UUID", c, b, 403, "manifest EK")
c, b, _ = guest(vmpl=2); case("report from VMPL 2 (guest kernel, not the SVSM)", c, b, 403, "VMPL")
c, b, _ = guest(uuid_="11111111-2222-3333-4444-555555555555"); case("UUID not in the registrar", c, b, 403, "manifest EK")
set_active(0)
c, b, _ = guest(); case("registrar entry not active", c, b, 403, "not active")
set_active(1)

kl_set(status="TIMEOUT", age=15); c, b, _ = guest(); case("Keylime TIMEOUT (agent silent)", c, b, 403, "'TIMEOUT'")
kl_set(status="FAIL"); c, b, _ = guest(); case("Keylime FAIL (PCR mismatch)", c, b, 403, "'FAIL'")
kl_set(status="PENDING"); c, b, _ = guest(); case("Keylime PENDING (just enrolled)", c, b, 403, "'PENDING'")
kl_set(age=8); c, b, _ = guest(); case("PASS but 8 s old (agent just died)", c, b, 403, "s old")
kl_set(http=404); c, b, _ = guest(); case("agent not enrolled at the verifier (404)", c, b, 403, "HTTP 404")
kl_set(down=True); c, b, _ = guest(); case("verifier drops the connection", c, b, 403, "not reachable")
kl_set(policy=json.dumps({"0": [PCR["0"]], "4": [PCR["4"]], "mask": "0x11"}))
c, b, _ = guest(); case("enrolled without PCR 12 (another add-on passes)", c, b, 403, "PCR 12 not enforced")
kl_set(policy=json.dumps({"0": [PCR["0"]], "4": [PCR["4"], "ab" * 32], "12": [PCR["12"]], "mask": "0x1011"}))
c, b, _ = guest(); case("PCR 4 allows the good AND another value", c, b, 403, "PCR 4 also accepts")
kl_set(policy=json.dumps({**{k: [v] for k, v in PCR.items()}, "mask": "0x11"}))
c, b, _ = guest(); case("PCR 12 listed but not in the mask", c, b, 403, "not in the mask")
kl_set(policy=json.dumps({"0": ["0x" + PCR["0"].upper()], "4": [PCR["4"]], "12": [PCR["12"]], "mask": "0x1011"}))
c, b, sk = guest(); case("same values, written 0x… upper case", c, b, 200, sk=sk)
kl_set()

c, b = post(b"not a tarball"); case("body is not a gzip'ed tar", c, b, 400, "MALFORMED")
c, b, _ = guest(drop=["pk.der"]); case("pk.der missing", c, b, 400, "missing pk.der")
c, b, _ = guest(extra={"../../etc/passwd": b"x" * 40}); case("extra member with a path", c, b, 400, "unexpected member")
c, b, _ = guest(sk_pk=newkey(1024)); case("RSA-1024 key", c, b, 400, "MALFORMED")
ek = ec.generate_private_key(ec.SECP384R1()).public_key().public_bytes(
    serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)
c, b, _ = guest(sk_pk=(None, ek)); case("EC key instead of RSA", c, b, 400, "MALFORMED")
c, b, sk = guest(sk_pk=newkey(2048)); case("RSA-2048 key (minimum)", c, b, 200, sk=sk)
c, b, _ = guest(uuid_="not-a-uuid-at-all-not-a-uuid-at-all"); case("agent_uuid not a UUID", c, b, 400, "not a UUID")

# policy file changed while the KBS runs: re-read per request
pol = json.loads(POLICY_FILE.read_text()); pol["required_pcrs"]["12"] = ["cd" * 32]
POLICY_FILE.write_text(json.dumps(pol))
c, b, _ = guest(); case("release policy now requires another PCR 12", c, b, 403, "PCR 12 also accepts")
pol["required_pcrs"]["12"] = [PCR["12"]]; POLICY_FILE.write_text(json.dumps(pol))

# --- the real guest script, with a stubbed configfs-tsm ----------------------------------------
stub = T / "stubbin"; stub.mkdir()
tsm = T / "tsm"; tsm.mkdir()
fake_svsm = T / "fake_svsm.py"
fake_svsm.write_text(f'''import hashlib, os, struct, sys, time, signal
sys.path.insert(0, {str(Path(__file__).resolve().parent)!r})
signal.alarm(30)
d = sys.argv[1]
while not (os.path.exists(d + "/inblob") and os.path.getsize(d + "/inblob") == 64):
    time.sleep(0.01)
inb = open(d + "/inblob", "rb").read()
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature
k = serialization.load_pem_private_key(open({str(T / "_keys" / "vcek.pem")!r}, "rb").read(), None)
man = open({str(GS / "evidence" / "manifest.bin")!r}, "rb").read()
rep = bytearray(open({str(GS / "evidence" / "report.bin")!r}, "rb").read())
rep[0x50:0x90] = hashlib.sha512(inb + man).digest()
r, s = decode_dss_signature(k.sign(bytes(rep[:0x2A0]), ec.ECDSA(hashes.SHA384())))
rep[0x2A0:0x2A0 + 72] = r.to_bytes(72, "little"); rep[0x2E8:0x2E8 + 72] = s.to_bytes(72, "little")
open(d + "/outblob", "wb").write(rep)
open(d + "/manifestblob", "wb").write(man)
''')
(stub / "mkdir").write_text(f'''#!/bin/bash
/bin/mkdir "$@" || exit $?
last="${{@: -1}}"
case "$last" in {tsm}/*)
    echo 1 > "$last/generation"; echo sev_guest > "$last/provider"
    mkfifo "$last/outblob" "$last/manifestblob"
    {PY} -I {fake_svsm} "$last" </dev/null >/dev/null 2>&1 &
esac
''')
(stub / "rmdir").write_text(f'''#!/bin/bash
case "${{@: -1}}" in {tsm}/*) rm -rf "${{@: -1}}" ;; *) /bin/rmdir "$@" ;; esac
''')
for f in ("mkdir", "rmdir"):
    (stub / f).chmod(0o755)
(T / "agent.conf").write_text(f'[agent]\nuuid = "{UUID}"\nverifier_url = "https://x:8881"\n')
env = dict(os.environ, PATH=f"{stub}:{os.environ['PATH']}", TSM=str(tsm), AGENT_CONF=str(T / "agent.conf"))
run_dir = Path("/run") if os.access("/run", os.W_OK) else None


def bash_client(out):
    p = subprocess.run(["bash", str(HERE / "kbs-get-key.sh"), KBS + "/", str(out)], env=env,
                       capture_output=True, text=True, timeout=90)
    return p.returncode, (p.stdout + p.stderr).strip()


if run_dir is None:
    print("SKIP bash client: /run not writable here")
else:
    out = T / "released.key"
    kl_set(); rc, txt = bash_client(out)
    ok = rc == 0 and out.read_bytes() == SECRET and (out.stat().st_mode & 0o077) == 0
    RESULTS.append(ok)
    print(f"{'ok  ' if ok else 'FAIL'} {'kbs-get-key.sh: genuine (openssl keygen, OAEP decrypt)':52} exit {rc}  {txt.splitlines()[-1] if txt else ''}")
    out.unlink(missing_ok=True)
    kl_set(status="TIMEOUT", age=20); rc, txt = bash_client(out)
    ok = rc == 1 and "REFUSED" in txt and not out.exists()
    RESULTS.append(ok)
    print(f"{'ok  ' if ok else 'FAIL'} {'kbs-get-key.sh: Keylime TIMEOUT -> reason, no key file':52} exit {rc}  {txt.splitlines()[-1] if txt else ''}")
    left = [p.name for p in Path("/run").glob("svsm-kbs.*")] + [p.name for p in tsm.iterdir()]
    RESULTS.append(not left)
    print(f"{'ok  ' if not left else 'FAIL'} {'kbs-get-key.sh leaves no temp dir / configfs entry':52} {left or 'clean'}")
    kl_set()

kbs.terminate(); kbs.wait(5)
runs = sorted((T / "kbs-runs").iterdir())
decisions = [json.loads((r / "decision.json").read_text())["result"] for r in runs]
print(f"\nKBS run folders: {len(runs)} (RELEASED {decisions.count('RELEASED')}, REFUSED {decisions.count('REFUSED')}, "
      f"MALFORMED {decisions.count('MALFORMED')}, ERROR {decisions.count('ERROR')})")
print(f"{sum(RESULTS)}/{len(RESULTS)} cases as expected   (work folder {T})")
sys.exit(0 if all(RESULTS) and decisions.count("ERROR") == 0 else 1)
