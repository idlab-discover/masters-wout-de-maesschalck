#!/usr/bin/env python3
"""Scenario tests for svsm-attestd.py with fake registrar/verifier databases, a fake gate and a fake
keylime_tenant. Each step runs the service with --once at a chosen time (ATTESTD_NOW). Needs the sqlite3 CLI."""
import base64, json, os, sqlite3, subprocess, sys, tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
T = Path(tempfile.mkdtemp())
REG, CV, CALLS, NEXT = T / "reg.sqlite", T / "cv.sqlite", T / "calls.log", T / "gate_rc"
U = "d432fbb3-d2f1-4a97-9ef7-75bd81c00000"

def db(p, sql, *a):
    c = sqlite3.connect(p); c.execute(sql, a); c.commit(); c.close()
db(REG, "CREATE TABLE registrarmain (agent_id TEXT PRIMARY KEY, active INT, ek_tpm TEXT)")
db(CV, "CREATE TABLE verifiermain (agent_id TEXT PRIMARY KEY, last_received_quote INT)")

(T / "gate").write_text(f"""#!/bin/bash
rc=$(cat {NEXT}); echo "gate rc=$rc" >> {CALLS}
case $rc in
 0) sqlite3 {CV} "INSERT OR REPLACE INTO verifiermain VALUES ('{U}', NULL)";;
 1) sqlite3 {REG} "DELETE FROM registrarmain";;
esac
exit $rc
""")
(T / "tenant").write_text(f"""#!/bin/bash
echo "tenant $2" >> {CALLS}
[[ $2 == delete ]] && sqlite3 {CV} "DELETE FROM verifiermain"
[[ $2 == regdelete ]] && sqlite3 {REG} "DELETE FROM registrarmain"
exit 0
""")
for f in ("gate", "tenant"): os.chmod(T / f, 0o755)

ENV = dict(os.environ, UUID=U, REGDB=str(REG), CVDB=str(CV), GATE=str(T / "gate"), TENANT=str(T / "tenant"),
           KEYLIME_ENV=str(T / "none"), STATE=str(T / "state.json"), LOG=str(T / "attestd.log"),
           DEAD="60", FIRST="300", RETRY="20", MAX_GATES="3")

def ek(n): return base64.b64encode(b"\x00\x10" + bytes([n]) * 30).decode()
def register(n, active=1): db(REG, "INSERT OR REPLACE INTO registrarmain VALUES (?,?,?)", U, active, ek(n))
def quote(t): db(CV, "UPDATE verifiermain SET last_received_quote=? WHERE agent_id=?", t, U)
def run(t, gate_rc=0):
    NEXT.write_text(str(gate_rc)); CALLS.write_text("")
    r = subprocess.run([sys.executable, str(HERE / "svsm-attestd.py"), "--once"], env=dict(ENV, ATTESTD_NOW=str(t)),
                       capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    return CALLS.read_text().split("\n")[:-1], r.stdout
def rows():
    r = sqlite3.connect(REG).execute("SELECT count(*) FROM registrarmain").fetchone()[0]
    c = sqlite3.connect(CV).execute("SELECT count(*) FROM verifiermain").fetchone()[0]
    return r, c

fails = 0
def check(name, cond, info=""):
    global fails
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else f"   {info}"))
    fails += not cond

# 1. nothing registered: nothing happens
c, _ = run(1000); check("idle: no registration, no action", c == [], c)
# 2. registered but credential activation not done: wait
register(1, active=0); c, _ = run(1002); check("inactive registration: wait", c == [], c)
# 3. boot 1: active -> gate passes -> enrolled
register(1); c, o = run(1004, 0); check("boot 1: gate runs once and enrolls", c == ["gate rc=0"] and rows() == (1, 1), (c, o))
# 4. healthy agent quoting: no action
quote(1010); c, _ = run(1012); check("boot 1: attesting agent left alone", c == [], c)
quote(1060); c, _ = run(1100); check("boot 1: 40 s since quote < DEAD: left alone", c == [], c)
# 5. service restart mid-session: adopts, does not re-gate
Path(ENV["STATE"]).unlink(); quote(1100); c, o = run(1101)
check("restart: healthy agent adopted, no gate", c == [] and "adopt" in o, (c, o))
# 6. VM quit: no quote for > DEAD -> delete + regdelete
c, o = run(1200); check("VM quit: retire (delete + regdelete)", c == ["tenant delete", "tenant regdelete"] and rows() == (0, 0), (c, o))
# 7. boot 2: new EK registers -> gate
register(2); c, _ = run(1230, 0); check("boot 2: new EK gated and enrolled", c == ["gate rc=0"] and rows() == (1, 1), c)
# 8. enrolled, first quote late (the 2026-12-04 host case: count 0 after 60 s) -> NOT retired
c, _ = run(1300); check("boot 2: no quote 70 s after enrollment: still waiting (FIRST)", c == [], c)
c, _ = run(1500); check("boot 2: no quote 270 s after enrollment: still waiting", c == [], c)
quote(1510); c, _ = run(1520); check("boot 2: first quote at 280 s: attesting, left alone", c == [], c)
c, _ = run(1560); check("boot 2: 50 s after a quote: left alone", c == [], c)
c, _ = run(1580); check("boot 2: 70 s after the last quote: retire (DEAD)", c == ["tenant delete", "tenant regdelete"], c)
# 8b. never quotes at all -> retired after FIRST
register(2); c, _ = run(1590, 0); check("retired EK registers again: re-gated", c == ["gate rc=0"], c)
c, _ = run(1890); check("never quotes, 300 s: not yet", c == [], c)
c, o = run(1900); check("never quotes, 310 s: retire (no_first_quote)", c == ["tenant delete", "tenant regdelete"] and "no_first_quote" in o, (c, o))
# 9. same boot re-registers the retired EK -> re-gated (fresh nonce), count kept
register(2); c, _ = run(1910, 0); check("retired EK registers again: re-gated (3rd)", c == ["gate rc=0"], c)
st = json.loads(Path(ENV["STATE"]).read_text()); check("gate count kept across retire", st[list(st)[-1]]["gates"] == 3, st)
# 10. boot 3: verifier still holds a silent enrollment while a NEW EK registers -> delete first, then gate
db(REG, "DELETE FROM registrarmain"); quote(2000); register(3)
c, _ = run(2400, 0); check("new EK + stale enrollment: delete, then gate", c == ["tenant delete", "gate rc=0"], c)
# 11. gate rejects (fake vTPM) -> rejected; re-registration of that EK is removed again, no new gate
db(CV, "DELETE FROM verifiermain"); register(4); c, _ = run(2500, 1)
check("fake vTPM: gate rejects, registration removed", c == ["gate rc=1"] and rows() == (0, 0), c)
register(4); c, _ = run(2530); check("rejected EK registers again: regdelete, no gate", c == ["tenant regdelete"], c)
# 12. gate undecided (no evidence) -> retry after RETRY, give up after MAX_GATES, free the slot
register(5); c, _ = run(2600, 2); check("undecided: first gate", c == ["gate rc=2"], c)
c, _ = run(2610, 2); check("undecided: no retry before RETRY", c == [], c)
c, _ = run(2625, 2); check("undecided: retry 2", c == ["gate rc=2"], c)
c, _ = run(2650, 2); check("undecided: retry 3", c == ["gate rc=2"], c)
c, _ = run(2680, 2); check("undecided: give up after 3, regdelete", c == ["tenant regdelete"] and rows()[0] == 0, c)
# 13. gate exit 3 while the verifier holds the agent -> enrolled
db(CV, "INSERT INTO verifiermain VALUES (?, NULL)", U); register(6)
Path(ENV["STATE"]).write_text("{}")
c, _ = run(2700, 3); check("new EK, stale enrollment, gate exit 3: delete then gate", c == ["tenant delete", "gate rc=3"], c)
# 14. enrollment without registration, silent -> delete
db(REG, "DELETE FROM registrarmain"); db(CV, "INSERT OR REPLACE INTO verifiermain VALUES (?, 2700)", U)
c, _ = run(2800); check("silent enrollment, no registration: delete", c == ["tenant delete"] and rows() == (0, 0), c)
# 15. single instance
lock = open(Path(ENV["STATE"]).with_suffix(".lock"), "w"); import fcntl; fcntl.flock(lock, fcntl.LOCK_EX)
r = subprocess.run([sys.executable, str(HERE / "svsm-attestd.py"), "--once"], env=ENV, capture_output=True, text=True)
check("second instance refused", r.returncode != 0 and "another instance" in r.stderr, r.stderr)

print(f"\n{'ALL PASSED' if not fails else str(fails) + ' FAILED'}  (log: {ENV['LOG']})")
sys.exit(1 if fails else 0)
