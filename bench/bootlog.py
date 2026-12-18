#!/usr/bin/env python3
"""bootlog.py -- run a VM launcher in a pseudo-terminal and timestamp every console line (E27).

The launcher (launch-vm.sh, or launch-vm-nosvsm.sh) runs unchanged; this program sits between it
and your terminal, like `script`, and writes

    PREFIX.console.tsv   <host epoch of the line's first byte> TAB <line, ANSI escapes removed>
    PREFIX.debugcon.tsv  the same for the OVMF/SVSM debug port (only with --debugcon-fifo)
    PREFIX.meta.json     start/end times, the QEMU exec time (from qemu-stamp.sh), the guest block

All times are the host's wall clock (time.time()), so they line up with the KBS's and the gate's
run folders, which are named and stamped with the same clock.

Optionally it logs in on the serial console (--login root:toor), waits in the guest until the boot
has finished (--guest-wait S: `systemctl is-system-running --wait`), prints systemd's own timestamps
between @@BEGIN and @@END, and quits QEMU with Ctrl-A x (--quit). --timeout S quits QEMU in any case.

Usage:
    bootlog.py --out ~/svsm_test/logs/e27/svsm-01 [--debugcon-fifo FIFO] [--login root:toor]
               [--guest-wait 300] [--quit] [--timeout 900] -- LAUNCHER [ARGS...]
Standard library only.
"""
import argparse
import json
import os
import pty
import re
import select
import signal
import stat
import sys
import termios
import threading
import time
import tty

ANSI = re.compile(rb"\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b[()][0-9A-Za-z]|\x1b[=>78]")
MARKER = re.compile(r"^@@QEMU_EXEC (\d+\.\d+)")
LOGIN = re.compile(r"\S login: ?")                    # not anchored: kernel/SVSM lines may follow on the same line
PASSWORD = re.compile(r"[Pp]assword:\s*$")
PROMPT = re.compile(r"root@[^\s:]*:[^#\s]*# ")            # idem (seen 2026-11-21: SVSM WARN lines right after the prompt)
PROMPT_FALLBACK = 30      # seconds after the password: send the guest script even if no prompt was recognised
IDLE_FLUSH = 0.5          # a partial line (a prompt) is recorded after this many quiet seconds

UNITS = ("tpm2.target sysinit.target basic.target svsm-verifier-config.service keylime-push-agent.service "
         "svsm-evidence.service svsm-sysext.service serial-getty@ttyS0.service multi-user.target")


def guest_script(wait: int) -> str:
    """One line typed into the guest's root shell. The markers are split with "" so the echo of the
    typed line itself never matches @@BEGIN / @@END; only the output does."""
    return (
        f'W={int(wait)}; B=@@BE""GIN; E=@@E""ND; '
        f'[ "$W" -gt 0 ] && timeout "$W" systemctl is-system-running --wait >/dev/null 2>&1; '
        f'echo "$B"; echo "STATE $(systemctl is-system-running)"; '
        f'echo "VMPL $(dmesg | grep -o "SNP running at VMPL[0-9]" | head -n1)"; '
        f'echo "MGR $(systemctl show -p FirmwareTimestampMonotonic -p LoaderTimestampMonotonic '
        f'-p InitRDTimestampMonotonic -p UserspaceTimestampMonotonic -p FinishTimestampMonotonic | paste -sd" ")"; '
        f'for u in {UNITS}; do echo "UNIT $(systemctl show -p Id -p InactiveExitTimestampMonotonic '
        f'-p ActiveEnterTimestampMonotonic -p Result $u | paste -sd" ")"; done; '
        f'systemd-analyze 2>&1 | sed "s/^/SA /"; echo "$E"\r'
    )


class Lines:
    """Splits a byte stream into lines, each stamped with the time its first byte arrived."""

    def __init__(self, path):
        self.f = open(path, "w", buffering=1)
        self.buf = b""
        self.t_first = None
        self.t_last = 0.0
        self.records = []                     # (t, text), kept for the matching below
        self.nbytes = 0

    def feed(self, data: bytes, now: float):
        self.nbytes += len(data)
        parts = data.split(b"\n")
        for i, part in enumerate(parts):
            if part and self.t_first is None:
                self.t_first = now
            self.buf += part
            if i < len(parts) - 1:            # a newline ended this part
                self.emit(now)
        if data:
            self.t_last = now

    def emit(self, now):
        if self.t_first is None:
            self.t_first = now
        text = ANSI.sub(b"", self.buf).replace(b"\r", b"").decode("utf-8", "replace").replace("\t", " ")
        self.f.write(f"{self.t_first:.6f}\t{text}\n")
        self.records.append((self.t_first, text))
        self.buf, self.t_first = b"", None
        return text

    def partial(self) -> str:
        return ANSI.sub(b"", self.buf).replace(b"\r", b"").decode("utf-8", "replace")

    def flush_idle(self, now):
        if self.buf and now - self.t_last >= IDLE_FLUSH:
            return self.emit(now)
        return None

    def close(self, now):
        if self.buf:
            self.emit(now)
        self.f.close()


def debugcon_reader(fifo, out_path, holder):
    lines = Lines(out_path)
    holder["lines"] = lines
    try:
        fd = os.open(fifo, os.O_RDONLY)       # blocks until QEMU opens the FIFO for writing
    except OSError as e:
        holder["error"] = str(e)
        lines.close(time.time())
        return
    holder["opened"] = time.time()
    while True:
        try:
            data = os.read(fd, 65536)
        except OSError:
            break
        if not data:
            break
        lines.feed(data, time.time())
    os.close(fd)
    lines.close(time.time())


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", required=True, help="path prefix of the output files")
    ap.add_argument("--debugcon-fifo", help="create this FIFO; qemu-stamp.sh points -debugcon at it")
    ap.add_argument("--login", help="user:password for an automatic serial-console login")
    ap.add_argument("--guest-wait", type=int, default=0, help="seconds to wait in the guest for the boot to finish")
    ap.add_argument("--quit", action="store_true", help="quit QEMU (Ctrl-A x) after the guest block")
    ap.add_argument("--timeout", type=float, default=0, help="quit QEMU after this many seconds in any case")
    ap.add_argument("cmd", nargs=argparse.REMAINDER)
    a = ap.parse_args()
    cmd = a.cmd[1:] if a.cmd and a.cmd[0] == "--" else a.cmd
    if not cmd:
        ap.error("no launcher given (… -- LAUNCHER)")
    os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)

    meta = {"cmd": cmd, "start_epoch": time.time(), "qemu_exec_epoch": None, "login": None,
            "guest_block": [], "end_reason": None, "debugcon": None}
    holder, dthread = {}, None
    if a.debugcon_fifo:
        if os.path.exists(a.debugcon_fifo):
            if not stat.S_ISFIFO(os.stat(a.debugcon_fifo).st_mode):
                sys.exit(f"{a.debugcon_fifo} exists and is not a FIFO")
            os.unlink(a.debugcon_fifo)
        os.mkfifo(a.debugcon_fifo, 0o666)
        os.chmod(a.debugcon_fifo, 0o666)      # QEMU runs as root; root may open it anyway
        dthread = threading.Thread(target=debugcon_reader, daemon=True,
                                   args=(a.debugcon_fifo, a.out + ".debugcon.tsv", holder))
        dthread.start()

    con = Lines(a.out + ".console.tsv")
    user, password = (a.login.split(":", 1) + [""])[:2] if a.login else (None, None)
    state = "wait_login" if a.login else "none"
    in_block, quit_sent, since, t_state = False, None, 0, 0.0
    deadline = meta["start_epoch"] + a.timeout if a.timeout else None

    pid, fd = pty.fork()
    if pid == 0:
        try:
            os.execvp(cmd[0], cmd)
        except OSError as e:
            print(f"bootlog: cannot run {cmd[0]}: {e}", flush=True)
            os._exit(127)

    interactive = sys.stdin.isatty()
    old = termios.tcgetattr(0) if interactive else None
    if interactive:
        tty.setraw(0)

    def say(msg):
        sys.stderr.write(f"\r\n[bootlog] {msg}\r\n")
        sys.stderr.flush()

    def send(data: bytes):
        try:
            os.write(fd, data)
        except OSError:
            pass

    def quit_qemu(reason):
        nonlocal quit_sent
        if quit_sent is None:
            meta["end_reason"] = reason
            say(f"{reason}: sending Ctrl-A x")
            send(b"\x01x")
            quit_sent = time.time()

    def handle_line(t, text):
        nonlocal in_block
        m = MARKER.match(text)
        if m and meta["qemu_exec_epoch"] is None:
            meta["qemu_exec_epoch"] = float(m.group(1))
        if "@@BEGIN" in text:                 # the typed echo carries @@BE""GIN, never @@BEGIN
            in_block = True
            return
        if "@@END" in text:
            in_block = False
            if a.quit:
                quit_qemu("guest block done")
            return
        if in_block:
            meta["guest_block"].append(text)

    exit_status = None
    try:
        while True:
            now = time.time()
            if deadline and now > deadline:
                quit_qemu(f"timeout {a.timeout:.0f} s")
                deadline = None
            if quit_sent and now - quit_sent > 20:
                say("QEMU did not quit after Ctrl-A x; sending SIGTERM to the launcher "
                    "(if QEMU is still running: sudo pkill -f qemu-system-x86_64)")
                os.kill(pid, signal.SIGTERM)
                quit_sent = now + 1e9
            fds = [fd] + ([0] if interactive else [])
            r, _, _ = select.select(fds, [], [], 0.1)
            now = time.time()
            if fd in r:
                try:
                    data = os.read(fd, 65536)
                except OSError:
                    data = b""
                if not data:
                    break
                os.write(1, data)
                n_before = len(con.records)
                con.feed(data, now)
                for t, text in con.records[n_before:]:
                    handle_line(t, text)
            if 0 in r:
                data = os.read(0, 1024)
                if data:
                    send(data)
            text = con.flush_idle(now)
            if text is not None:
                handle_line(con.records[-1][0], text)
            # prompts have no newline: look at the partial line and at the last flushed one
            part = con.partial()
            rule = {"wait_login": LOGIN, "wait_password": PASSWORD, "wait_prompt": PROMPT}.get(state)
            # the prompt is usually the partial line; a systemd status line printed right after it
            # would push it into the records, so look at the records since the last step too
            hit = None
            if rule and rule.search(part):
                con.emit(now)                 # record the prompt as its own line before our echo joins it
                hit = con.records[-1][0]
            elif rule:
                hit = next((t for t, x in con.records[since:] if rule.search(x)), None)
            if hit is None and state == "wait_prompt" and now - t_state > PROMPT_FALLBACK:
                say(f"no shell prompt recognised {PROMPT_FALLBACK} s after the password: sending the guest script anyway")
                hit = now
            if hit is not None:
                since = len(con.records)
                time.sleep(0.2)
                t_state = time.time()
                if state == "wait_login":
                    meta["login"] = hit
                    send(user.encode() + b"\r")
                    state = "wait_password"
                elif state == "wait_password":
                    send(password.encode() + b"\r")
                    state = "wait_prompt"
                else:
                    send(guest_script(a.guest_wait).encode())
                    state = "sent"
        _, exit_status = os.waitpid(pid, 0)
    finally:
        if interactive:
            termios.tcsetattr(0, termios.TCSADRAIN, old)
        end = time.time()
        con.close(end)
        if a.debugcon_fifo:
            if "opened" not in holder:        # QEMU never opened it: unblock the reader thread
                try:
                    os.close(os.open(a.debugcon_fifo, os.O_WRONLY | os.O_NONBLOCK))
                except OSError:
                    pass
            if dthread:
                dthread.join(5)
            lines = holder.get("lines")
            meta["debugcon"] = {"opened_epoch": holder.get("opened"), "bytes": lines.nbytes if lines else 0,
                                "error": holder.get("error")}
            try:
                os.unlink(a.debugcon_fifo)    # a stale FIFO would make the next plain launch hang
            except OSError:
                pass
        meta["end_epoch"] = end
        meta["end_reason"] = meta["end_reason"] or "launcher exited"
        meta["exit_status"] = exit_status
        meta["console_bytes"] = con.nbytes
        with open(a.out + ".meta.json", "w") as f:
            json.dump(meta, f, indent=2)
            f.write("\n")
        if os.geteuid() == 0 and os.environ.get("SUDO_UID"):     # run via sudo: give the files back
            uid, gid = int(os.environ["SUDO_UID"]), int(os.environ.get("SUDO_GID", os.environ["SUDO_UID"]))
            for ext in (".console.tsv", ".debugcon.tsv", ".meta.json"):
                if os.path.exists(a.out + ext):
                    os.chown(a.out + ext, uid, gid)
    say(f"wrote {a.out}.console.tsv / .meta.json ({meta['end_reason']}; QEMU exec "
        f"{'seen' if meta['qemu_exec_epoch'] else 'NOT seen: was qemu-stamp.sh used?'}; "
        f"guest block {len(meta['guest_block'])} lines)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
