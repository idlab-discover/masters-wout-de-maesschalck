#!/usr/bin/env python3
"""kbs.py -- the developer's key broker (KBS): release the LUKS key of the extensions disk
only to a guest that is attested right now (thesis, Wout De Maesschalck, 2026; design:
attestation/architecture.md §3 steps 6-8 and §7, release rule: attestation/keylime-status-for-kbs.md §5).

Protocol (push-compatible: the guest opens every connection, nothing listens in the guest):

    GET  /kbs/v0/challenge  -> 64 random bytes n (single use, expires after --nonce-ttl s)
    POST /kbs/v0/key        <- gzip'ed tar with
                                 report.bin    SVSM attestation report (outblob), made with
                                               inblob = SHA-512(n || pk.der)
                                 manifest.bin  SVSM services manifest (manifestblob)
                                 pk.der        the guest's fresh RSA public key (SubjectPublicKeyInfo, DER)
                                 nonce.bin     n (only to look it up; the KBS uses its OWN copy)
                                 agent_uuid    Keylime agent UUID (a lookup hint only; the EK match binds)
                            -> 200 + RSA-OAEP-SHA256(pk, key)   (application/octet-stream)
                               403 + "REFUSED: <reason>"        (text/plain)

Release rule, in this order (each step relies on the ones before it):
  1. n was issued by this KBS, is unexpired and unused. It is spent now, whatever the outcome.
  2. svsm_ek_check.py (unchanged, the checker of the enrollment gate) PASSes on report + manifest
     with nonce := SHA-512(n || pk.der) recomputed HERE. That covers the pinned AMD chain, VCEK TCB
     and chip ID, the signature, VMPL 0, policy, measurement, minimum TCB,
     REPORT_DATA == SHA-512(inblob || manifest) -- so the AMD-signed report binds n, pk and the
     manifest -- and manifest vTPM EK == the EK Keylime's registrar holds for this UUID.
  3. The registrar row for the UUID is active (credential activation done).
  4. Keylime's verifier (REST over mutual TLS) says attestation_status == PASS and the last
     successful attestation is at most max_age_seconds old (PASS stays up to 10 s after an agent
     dies: E20). Any other status refuses.
  5. Keylime's tpm_policy is no weaker than the KBS's release policy: for every PCR the KBS requires,
     Keylime enforces it and every value Keylime accepts is one the KBS accepts.
  6. Return the key encrypted to pk. Only the guest that holds the private key can read it.

What the KBS does NOT need: a key of its own the guest trusts. A fake KBS learns nothing secret (n, the
report, the EK and pk are public) and can only hand out a wrong key, which either fails to unlock the
disk or unlocks one whose sysext does not match the measured svsm.sysext_roothash (step 3b): denial
of service, out of scope. So the guest <-> KBS channel is plain HTTP.

Run on the host with the Keylime venv's python (it has `cryptography`), in isolated mode:
    ~/svsm_test/keylime-venv/bin/python -I ~/svsm_test/svsm-check/kbs.py
Paths default to $SVSM_TEST (else ~/svsm_test); the release policy is re-read for every request.
Standard library + `cryptography` only.
"""
import argparse
import datetime
import gzip
import hashlib
import http.server
import io
import json
import os
import secrets
import sqlite3
import ssl
import subprocess
import sys
import tarfile
import threading
import time
import urllib.error
import urllib.request
import uuid
from pathlib import Path

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding, rsa

MAX_BODY = 64 * 1024                       # a real request is about 2 KB
# name -> (min size, max size) of each file the guest may send; nothing else is accepted
MEMBERS = {"report.bin": (0x4A0, 0x4A0), "manifest.bin": (24, 8192), "pk.der": (200, 2048),
           "nonce.bin": (64, 64), "agent_uuid": (32, 64)}
MIN_RSA_BITS = 2048


def utc(ts=None):
    return datetime.datetime.fromtimestamp(ts if ts is not None else time.time(),
                                           datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


class Refused(Exception):
    """A request that is well-formed but must not get the key (HTTP 403)."""


class Malformed(Exception):
    """A request the KBS cannot even read (HTTP 400)."""


# --- nonces ---------------------------------------------------------------------------
class NonceStore:
    """Single-use nonces with a lifetime. take() removes the nonce whether or not the
    request that follows is granted: one nonce, one try."""

    def __init__(self, ttl, limit=1000):
        self.ttl, self.limit = ttl, limit
        self.lock = threading.Lock()
        self.issued = {}                                   # nonce bytes -> expiry (monotonic)

    def new(self):
        n = secrets.token_bytes(64)
        with self.lock:
            now = time.monotonic()
            self.issued = {k: v for k, v in self.issued.items() if v > now}
            while len(self.issued) >= self.limit:          # bound the memory a flood can use
                self.issued.pop(next(iter(self.issued)))
            self.issued[n] = now + self.ttl
        return n

    def take(self, n):
        with self.lock:
            exp = self.issued.pop(n, None)
        if exp is None:
            raise Refused("unknown or already used nonce")
        if exp < time.monotonic():
            raise Refused("nonce expired")


# --- request parsing --------------------------------------------------------------------
def read_request(body: bytes) -> dict:
    """The tarball, read in memory: only the expected regular files, each within its size
    range, no paths, nothing extracted to disk."""
    if len(body) > MAX_BODY:
        raise Malformed("request too large")
    try:
        raw = gzip.decompress(body)
        if len(raw) > 4 * MAX_BODY:
            raise Malformed("request too large after decompression")
        files = {}
        with tarfile.open(fileobj=io.BytesIO(raw), mode="r:") as tf:
            for m in tf.getmembers():
                name = m.name[2:] if m.name.startswith("./") else m.name
                if name not in MEMBERS or not m.isreg():
                    raise Malformed(f"unexpected member {m.name!r}")
                if name in files:
                    raise Malformed(f"{name} appears twice")
                lo, hi = MEMBERS[name]
                if not lo <= m.size <= hi:
                    raise Malformed(f"{name} is {m.size} bytes, expected {lo}..{hi}")
                files[name] = tf.extractfile(m).read()
    except (OSError, EOFError, tarfile.TarError) as e:
        raise Malformed(f"not a gzip'ed tar: {e}")
    missing = sorted(set(MEMBERS) - set(files))
    if missing:
        raise Malformed("missing " + ", ".join(missing))
    try:
        files["agent_uuid"] = str(uuid.UUID(files["agent_uuid"].decode("ascii").strip()))
    except (UnicodeDecodeError, ValueError):
        raise Malformed("agent_uuid is not a UUID")
    return files


def load_pk(der: bytes):
    try:
        pk = serialization.load_der_public_key(der)
    except ValueError as e:
        raise Malformed(f"pk.der is not a DER public key: {e}")
    if not isinstance(pk, rsa.RSAPublicKey) or pk.key_size < MIN_RSA_BITS:
        raise Malformed(f"pk.der must be an RSA key of at least {MIN_RSA_BITS} bits")
    return pk


# --- the checks -------------------------------------------------------------------------
class KBS:
    def __init__(self, a):
        self.a = a
        self.nonces = NonceStore(a.nonce_ttl)
        self.ctx = ssl.create_default_context(cafile=str(a.verifier_ca))
        # Python >= 3.13 adds VERIFY_X509_STRICT, which refuses CA certificates without an Authority Key
        # Identifier (Keylime's self-made CA may lack one; curl accepts it). Trust still comes only from the
        # pinned Keylime CA file, hostname checking stays on.
        self.ctx.verify_flags &= ~getattr(ssl, "VERIFY_X509_STRICT", 0)
        self.ctx.load_cert_chain(str(a.client_cert), str(a.client_key))
        # never through a proxy: the KBS <-> Keylime link is a direct, authenticated one
        self.opener = urllib.request.build_opener(urllib.request.ProxyHandler({}),
                                                  urllib.request.HTTPSHandler(context=self.ctx))
        self.run_lock = threading.Lock()

    def policy(self) -> dict:
        p = json.loads(Path(self.a.release_policy).read_text())
        req = p.get("required_pcrs")
        if not isinstance(req, dict) or not req:
            raise ValueError("release policy has no required_pcrs")
        for pcr, vals in req.items():
            if not (str(pcr).isdigit() and 0 <= int(pcr) <= 23) or not isinstance(vals, list) or not vals:
                raise ValueError(f"release policy: bad entry for PCR {pcr!r}")
            for v in vals:
                if len(norm(v)) != 64 or any(c not in "0123456789abcdef" for c in norm(v)):
                    raise ValueError(f"release policy: PCR {pcr} value {v!r} is not a sha256 hex digest")
        if not Path(p["key_file"]).is_file():
            raise ValueError(f"release policy: key_file {p['key_file']} not found")
        p.setdefault("max_age_seconds", 5)
        return p

    def svsm_check(self, files, inblob, rundir: Path) -> None:
        ev = rundir / "evidence"
        ev.mkdir()
        (ev / "report.bin").write_bytes(files["report.bin"])
        (ev / "manifest.bin").write_bytes(files["manifest.bin"])
        (ev / "nonce.bin").write_bytes(inblob)        # the KBS's own value, never the guest's file
        cmd = [sys.executable, "-I", str(self.a.checker), "--evidence", str(ev), "--certs", str(self.a.certs),
               "--reference", str(self.a.reference), "--registrar-db", str(self.a.registrar_db),
               "--agent-id", files["agent_uuid"], "--json", str(rundir / "svsm-check.json")]
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
        (rundir / "svsm-check.out").write_text(p.stdout + p.stderr)
        if p.returncode != 0:
            fails = [ln[5:].strip() for ln in p.stdout.splitlines() if ln.startswith("FAIL")]
            why = "; ".join(f.split("  ")[0] for f in fails) or (p.stderr.strip().splitlines() or ["?"])[-1]
            raise Refused(f"SVSM report check failed (exit {p.returncode}): {why}")

    def registrar_active(self, agent_id) -> None:
        con = sqlite3.connect(f"file:{self.a.registrar_db}?mode=ro", uri=True)
        try:
            row = con.execute("SELECT active FROM registrarmain WHERE agent_id = ?", (agent_id,)).fetchone()
        finally:
            con.close()
        if not row:
            raise Refused("agent not in the registrar")
        if not row[0]:
            raise Refused("registrar entry not active (credential activation not done)")

    def keylime_status(self, agent_id) -> dict:
        url = f"{self.a.verifier_url.rstrip('/')}/agents/{agent_id}"
        try:
            with self.opener.open(url, timeout=5) as r:
                body = json.load(r)
        except urllib.error.HTTPError as e:
            raise Refused(f"verifier answered HTTP {e.code} for this agent (not enrolled?)")
        except (urllib.error.URLError, OSError, ValueError) as e:
            raise Refused(f"verifier not reachable: {e}")
        res = body.get("results") or {}
        if agent_id in res and isinstance(res[agent_id], dict):    # tolerate {uuid: {...}}
            res = res[agent_id]
        return res

    def decide(self, files, rundir: Path) -> bytes:
        pol = self.policy()
        n = files["nonce.bin"]
        self.nonces.take(n)                                                  # 1
        pk = load_pk(files["pk.der"])
        inblob = hashlib.sha512(n + files["pk.der"]).digest()
        self.svsm_check(files, inblob, rundir)                               # 2
        agent = files["agent_uuid"]
        self.registrar_active(agent)                                         # 3
        st = self.keylime_status(agent)                                      # 4
        (rundir / "keylime-status.json").write_text(json.dumps(st, indent=2))
        status = st.get("attestation_status")
        if status != "PASS":
            raise Refused(f"Keylime attestation_status is {status!r}, not 'PASS'")
        last = st.get("last_successful_attestation")
        if not isinstance(last, (int, float)):
            raise Refused("Keylime reports no successful attestation")
        age = time.time() - last
        if not -2 <= age <= pol["max_age_seconds"]:
            raise Refused(f"last successful attestation is {age:.1f} s old (limit {pol['max_age_seconds']} s)")
        weaker = policy_weaknesses(st.get("tpm_policy"), pol["required_pcrs"])   # 5
        if weaker:
            raise Refused("Keylime's policy is weaker than the release policy: " + "; ".join(weaker))
        secret = Path(pol["key_file"]).read_bytes()                          # 6
        return pk.encrypt(secret, padding.OAEP(mgf=padding.MGF1(hashes.SHA256()),
                                               algorithm=hashes.SHA256(), label=None))

    def new_rundir(self) -> Path:
        with self.run_lock:
            base = Path(self.a.runs_dir) / datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%S.%fZ")
            base.mkdir(parents=True)
        return base


def norm(v) -> str:
    v = str(v).strip().lower()
    return v[2:] if v.startswith("0x") else v


def policy_weaknesses(tpm_policy, required: dict) -> list:
    """Keylime's tpm_policy (a JSON string inside the JSON, E20) must enforce every PCR the KBS
    requires, and allow nothing for it that the KBS would not allow. Containing the good value is
    not enough: a policy ["good", "evil"] PASSes a guest that shows "evil"."""
    if isinstance(tpm_policy, str):
        try:
            tpm_policy = json.loads(tpm_policy)
        except ValueError:
            return ["tpm_policy is not JSON"]
    if not isinstance(tpm_policy, dict):
        return ["no tpm_policy in the verifier's answer"]
    try:
        mask = int(str(tpm_policy.get("mask", "0x0")), 16)
    except ValueError:
        return ["tpm_policy mask is not hex"]
    out = []
    for pcr, ok_vals in sorted(required.items(), key=lambda kv: int(kv[0])):
        kl = tpm_policy.get(str(pcr))
        if not kl:
            out.append(f"PCR {pcr} not enforced")
            continue
        if not mask >> int(pcr) & 1:
            out.append(f"PCR {pcr} not in the mask {hex(mask)}")
        extra = sorted({norm(v) for v in kl} - {norm(v) for v in ok_vals})
        if extra:
            out.append(f"PCR {pcr} also accepts {extra[0][:16]}…" + (f" (+{len(extra) - 1})" if len(extra) > 1 else ""))
    return out


# --- HTTP -------------------------------------------------------------------------------
class Handler(http.server.BaseHTTPRequestHandler):
    server_version = "thesis-kbs/0"
    kbs: KBS = None

    def log_message(self, fmt, *args):                       # one line per request, UTC
        print(f"{utc()} {self.client_address[0]} {fmt % args}", flush=True)

    def reply(self, code, body: bytes, ctype="text/plain; charset=utf-8"):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path != "/kbs/v0/challenge":
            return self.reply(404, b"not found\n")
        self.reply(200, self.kbs.nonces.new(), "application/octet-stream")

    def do_POST(self):
        if self.path != "/kbs/v0/key":
            return self.reply(404, b"not found\n")
        try:
            length = int(self.headers.get("Content-Length", "-1"))
        except ValueError:
            length = -1
        if not 0 < length <= MAX_BODY:
            return self.reply(400, b"MALFORMED: Content-Length missing or too large\n")
        body = self.rfile.read(length)
        rundir = self.kbs.new_rundir()
        (rundir / "request.tgz").write_bytes(body)
        decision = {"time_utc": utc(), "client": self.client_address[0]}
        try:
            files = read_request(body)
            decision["agent_uuid"] = files["agent_uuid"]
            decision["nonce_sha256"] = hashlib.sha256(files["nonce.bin"]).hexdigest()[:16]
            decision["pk_sha256"] = hashlib.sha256(files["pk.der"]).hexdigest()[:16]
            wrapped = self.kbs.decide(files, rundir)
        except Malformed as e:
            decision.update(result="MALFORMED", reason=str(e))
            code, out, ctype = 400, f"MALFORMED: {e}\n".encode(), "text/plain; charset=utf-8"
        except Refused as e:
            decision.update(result="REFUSED", reason=str(e))
            code, out, ctype = 403, f"REFUSED: {e}\n".encode(), "text/plain; charset=utf-8"
        except Exception as e:                                # fail closed on anything unexpected
            decision.update(result="ERROR", reason=f"{type(e).__name__}: {e}")
            code, out, ctype = 500, b"ERROR: internal error, no key\n", "text/plain; charset=utf-8"
        else:
            decision.update(result="RELEASED", reason="all checks passed")
            code, out, ctype = 200, wrapped, "application/octet-stream"
        (rundir / "decision.json").write_text(json.dumps(decision, indent=2) + "\n")
        print(f"{decision['time_utc']} {decision['result']:9} agent={decision.get('agent_uuid', '?')} "
              f"{decision['reason']}  [{rundir.name}]", flush=True)
        self.reply(code, out, ctype)


def main() -> int:
    home = Path(os.environ.get("SVSM_TEST") or Path.home() / "svsm_test")
    chk, cv = home / "svsm-check", home / "keylime-state" / "cv_ca"
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--listen", default="127.0.0.1", help="address to bind (slirp: the guest's 10.0.2.2 is the host's 127.0.0.1)")
    ap.add_argument("--port", type=int, default=8767)
    ap.add_argument("--release-policy", type=Path, default=chk / "kbs-policy.json")
    ap.add_argument("--checker", type=Path, default=chk / "svsm_ek_check.py")
    ap.add_argument("--reference", type=Path, default=chk / "reference.json")
    ap.add_argument("--certs", type=Path, default=chk / "certs")
    ap.add_argument("--registrar-db", type=Path, default=home / "keylime-state" / "reg_data.sqlite")
    ap.add_argument("--verifier-url", default="https://localhost:8881/v2.6")
    ap.add_argument("--verifier-ca", type=Path, default=cv / "cacert.crt")
    ap.add_argument("--client-cert", type=Path, default=cv / "client-cert.crt")
    ap.add_argument("--client-key", type=Path, default=cv / "client-private.pem")
    ap.add_argument("--runs-dir", type=Path, default=chk / "kbs-runs")
    ap.add_argument("--nonce-ttl", type=float, default=60.0)
    a = ap.parse_args()
    for p in (a.checker, a.reference, a.registrar_db, a.verifier_ca, a.client_cert, a.client_key):
        if not p.is_file():
            print(f"missing: {p}", file=sys.stderr)
            return 2
    Handler.kbs = KBS(a)
    try:
        pol = Handler.kbs.policy()
    except (OSError, ValueError, KeyError) as e:
        print(f"release policy {a.release_policy}: {e}", file=sys.stderr)
        return 2
    srv = http.server.ThreadingHTTPServer((a.listen, a.port), Handler)
    print(f"{utc()} KBS on http://{a.listen}:{a.port}/kbs/v0/  verifier {a.verifier_url}  "
          f"policy PCRs {','.join(sorted(pol['required_pcrs'], key=int))}, max age {pol['max_age_seconds']} s, "
          f"key {Path(pol['key_file']).name} ({Path(pol['key_file']).stat().st_size} bytes)", flush=True)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
