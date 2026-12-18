#!/usr/bin/env python3
"""svsm-attestd.py -- the verifier's enrollment service: every guest that registers is gated and
enrolled without anyone typing a command.

In the architecture the SVSM check (svsm_ek_check.py, run by gate-enroll.sh) is part of the verifier.
Keylime 7.14.3 has no hook for it, so this service runs next to the verifier and registrar and drives
the existing, unchanged gate. It reads the registrar's and the verifier's databases read-only, and only
changes Keylime state through keylime_tenant (delete / regdelete) and the gate (add / regdelete).

Per poll, for the agent UUID:
  * a registered, active EK it has not decided on            -> run the gate
        exit 0 enrolled  | 1 rejected (the gate removed the registration)
        exit 2 undecided -> retry after RETRY s, at most MAX_GATES runs per EK, then remove it
        exit 3 "already enrolled" -> enrolled if the verifier holds the agent
  * an enrolled EK with no quote for DEAD s (VM quit, agent silent) -> delete + regdelete, so the
    next boot's new EK can register (the registrar refuses a new EK under a known UUID). An agent that
    has not sent its FIRST quote yet gets FIRST s from enrollment: before enrollment it fails
    authentication and retries slowly, so the first quote can come more than a minute late (seen
    2026-12-04: count 0 after 60 s), and a wrongly retired agent does not register again by itself
  * a rejected / given-up EK that registers again              -> regdelete again, no new gate
  * a verifier enrollment without a fresh quote while a NEW EK registers -> delete it first
Deleting a registration never grants trust: the next EK must still pass the gate, and the KBS repeats
the SVSM check before it releases a key.

State (per EK) is kept in STATE so a restart does not re-gate a healthy, attesting agent.
Not with run-series.sh / attest-auto.sh: they run the gate and the deletes themselves (stop this first).

Usage:   svsm-attestd.py [--once]            (host, in its own tmux window; stdlib only)
Settings (environment): UUID, REGDB, CVDB, GATE, TENANT, KEYLIME_ENV, STATE, LOG,
                        POLL (s, 2), DEAD (s, 60), FIRST (s, 300), RETRY (s, 20), MAX_GATES (3)
"""
import base64, fcntl, hashlib, json, os, sqlite3, subprocess, sys, time
from pathlib import Path

H = Path.home() / "svsm_test"
E = os.environ.get
UUID = E("UUID", "d432fbb3-d2f1-4a97-9ef7-75bd81c00000")
REGDB = Path(E("REGDB", H / "keylime-state/reg_data.sqlite"))
CVDB = Path(E("CVDB", H / "keylime-state/cv_data.sqlite"))
GATE = E("GATE", str(H / "svsm-check/gate-enroll.sh"))
TENANT = E("TENANT", "keylime_tenant")
KEYLIME_ENV = E("KEYLIME_ENV", str(H / "keylime-env.sh"))
STATE = Path(E("STATE", H / "svsm-check/attestd-state.json"))
LOG = Path(E("LOG", H / f"logs/attestd-{time.strftime('%F')}.log"))
POLL, DEAD, RETRY = float(E("POLL", "2")), float(E("DEAD", "60")), float(E("RETRY", "20"))
FIRST = float(E("FIRST", "300"))
MAX_GATES = int(E("MAX_GATES", "3"))


def now() -> float:
    return float(E("ATTESTD_NOW", time.time()))           # ATTESTD_NOW: tests only


def log(event: str, **kw) -> None:
    line = f"{time.strftime('%FT%TZ', time.gmtime(now()))} {event} " + " ".join(f"{k}={v}" for k, v in kw.items())
    print(line, flush=True)
    LOG.parent.mkdir(parents=True, exist_ok=True)
    with LOG.open("a") as f:
        f.write(line + "\n")


def query(db: Path, sql: str):
    if not db.exists():
        return None
    try:
        con = sqlite3.connect(f"file:{db}?mode=ro", uri=True, timeout=2)
        try:
            return con.execute(sql, (UUID,)).fetchone()
        finally:
            con.close()
    except sqlite3.Error as e:
        log("db_error", db=db.name, error=str(e).replace(" ", "_"))
        return None


def registrar():
    """(active, short EK hash) or None. The hash is over TPMT_PUBLIC, as gate-enroll.sh prints it."""
    row = query(REGDB, "SELECT active, ek_tpm FROM registrarmain WHERE agent_id = ?")
    if not row or not row[1]:
        return None
    return bool(row[0]), hashlib.sha256(base64.b64decode(row[1])[2:]).hexdigest()[:16]


def verifier():
    """Seconds since the verifier last received a quote from this agent (inf if never), or None."""
    row = query(CVDB, "SELECT last_received_quote FROM verifiermain WHERE agent_id = ?")
    if row is None:
        return None
    return now() - float(row[0]) if row[0] else float("inf")


def keylime(*args: str, stdout=None) -> int:
    """Run a command with Keylime's environment (venv, KEYLIME_DIR), as the gate expects."""
    cmd = " ".join(f"'{a}'" for a in args)
    pre = f". '{KEYLIME_ENV}' && " if Path(KEYLIME_ENV).exists() else ""
    return subprocess.run(["bash", "-c", pre + cmd], stdin=subprocess.DEVNULL,
                          stdout=stdout, stderr=subprocess.STDOUT).returncode


def tenant(cmd: str) -> None:
    with LOG.open("a") as f:
        rc = keylime(TENANT, "-c", cmd, "-u", UUID, stdout=f)
    log("tenant", cmd=cmd, rc=rc)


def load() -> dict:
    try:
        return json.loads(STATE.read_text())
    except (OSError, ValueError):
        return {}


def save(s: dict) -> None:
    tmp = STATE.with_suffix(".tmp")
    tmp.write_text(json.dumps(s, indent=1))
    os.replace(tmp, STATE)


def run_gate(s: dict, ek: str) -> None:
    st = s.setdefault(ek, {"gates": 0})
    if st["gates"] >= MAX_GATES:
        st.update(status="given_up", t=now())
        log("give_up", ek=ek, gates=st["gates"])
        tenant("regdelete")
        return
    st["gates"] += 1
    log("gate_start", ek=ek, attempt=st["gates"])
    with LOG.open("a") as f:
        rc = keylime(GATE, stdout=f)
    log("gate_end", ek=ek, rc=rc)
    if rc == 0:
        st.update(status="enrolled", t=now())
    elif rc == 1:
        st.update(status="rejected", t=now())            # the gate already ran regdelete
    elif rc == 3 and verifier() is not None:
        st.update(status="enrolled", t=now())
    else:
        st.update(status="undecided", t=now(), retry_at=now() + RETRY)


def step(s: dict) -> None:
    reg, age = registrar(), verifier()
    if reg is None:
        if age is not None and age > DEAD:                 # enrolled, no registration, silent
            log("stale_enrollment", reason="no_registration", quote_age=age)
            tenant("delete")
        return
    active, ek = reg
    if not active:
        return                                             # credential activation still running
    st = s.get(ek)
    status = st.get("status") if st else None
    if status is None or status == "retired":
        if age is not None:
            if status is None and age <= DEAD:             # e.g. service restarted mid-session
                s[ek] = {"status": "enrolled", "t": now(), "gates": 0}
                log("adopt", ek=ek, quote_age=round(age, 1))
                return
            log("stale_enrollment", reason="new_ek", ek=ek)
            tenant("delete")
        run_gate(s, ek)
    elif status == "enrolled":
        if age is None:
            log("enrollment_gone", ek=ek)                  # deleted at the verifier by someone else
            st["status"] = "retired"
            return
        silent = now() - st["t"] > FIRST if age == float("inf") else min(age, now() - st["t"]) > DEAD
        if silent:
            log("retire", ek=ek, reason="no_first_quote" if age == float("inf") else f"no_quote_for_{int(DEAD)}s")
            tenant("delete")
            tenant("regdelete")
            st["status"] = "retired"
    elif status in ("rejected", "given_up"):
        log("refuse_again", ek=ek, status=status)
        tenant("regdelete")
    elif status == "undecided" and now() >= st.get("retry_at", 0):
        run_gate(s, ek)


def main() -> None:
    STATE.parent.mkdir(parents=True, exist_ok=True)
    lock = open(STATE.with_suffix(".lock"), "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        sys.exit("svsm-attestd: another instance is running")
    once = "--once" in sys.argv[1:]
    if not once:
        log("start", uuid=UUID, gate=GATE, dead=DEAD, first=FIRST, max_gates=MAX_GATES)
    while True:
        s = load()
        step(s)
        save(s)
        if once:
            return
        time.sleep(POLL)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        log("stop")
