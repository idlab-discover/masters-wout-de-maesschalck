#!/usr/bin/env python3
"""analyse.py -- E27: turn the logs of run-series.sh into per-boot phase times and a summary.

    python3 analyse.py ~/svsm_test/logs/e27-2026-11-22 [--skip-first] [--kbs-runs DIR]

Reads <label>-NN.console.tsv / .debugcon.tsv / .meta.json / .attest.log, the gate's run folder
named in the attest log, and the KBS's per-request folders (default ~/svsm_test/svsm-check/kbs-runs)
whose time falls inside the boot. Writes into the same folder:

    phases.csv      one row per boot, every metric in seconds (the raw data for your own analysis)
    stats.csv       one row per (label, metric): n, mean, sd, sem, 95% CI of the mean, median, q1, q3,
                    min, max (long format: easy for pandas, R, pgfplots)
    comparison.csv  per metric and pair of labels: difference of the means with its standard error and
                    a Welch 95% CI, and the difference of the medians
    summary.md      the same as readable tables

sd = sample standard deviation (n-1); sem = sd/sqrt(n); CI = mean +- t(0.975, n-1) * sem.
Quartiles: statistics.quantiles(method="inclusive").

Time zero of a boot is the moment qemu-stamp.sh exec'd QEMU (@@QEMU_EXEC). Where a metric's marker
is missing from a log, the cell stays empty and the marker is listed in phases.csv's "missing" column.
How each metric is defined: METRICS below and analyse_boot(). Standard library only.
"""
import argparse
import csv
import datetime
import json
import os
import re
import statistics
import sys
from pathlib import Path

PRINTK = re.compile(r"^\[\s*(\d+\.\d+)\]\s?(.*)$")

# (name, label in the summary)
METRICS = [
    ("svsm_start", "QEMU exec -> first SVSM line"),
    ("svsm_init", "first SVSM line -> SVSM 'Launching Firmware'"),
    ("fw_first_debug", "QEMU exec -> first debug-port line"),
    ("firmware", "firmware start -> kernel entry (est.)"),
    ("pre_kernel", "QEMU exec -> kernel entry (est.)"),
    ("kernel", "kernel entry -> 'Run /init' (printk)"),
    ("initrd", "'Run /init' -> 'Switching root' (printk)"),
    ("userspace_login", "switch root -> login prompt"),
    ("to_login", "QEMU exec -> login prompt"),
    ("g_initrd", "guest: initrd start -> switch root (systemd)"),
    ("g_userspace_finish", "guest: switch root -> boot finished (systemd)"),
    ("g_agent_started", "kernel entry -> keylime-push-agent active"),
    ("registered", "QEMU exec -> agent registered (registrar)"),
    ("gate_start_delay", "registered -> gate started"),
    ("gate_evidence", "gate: nonce served -> evidence received"),
    ("gate_check", "gate: evidence -> svsm_ek_check.py verdict"),
    ("gate_enroll", "gate: verdict -> tenant add done"),
    ("enrolled", "QEMU exec -> enrolled"),
    ("kbs_requests", "KBS requests until release (count)"),
    ("kbs_proc_median", "KBS processing per request, median"),
    ("kbs_rel_check", "KBS released request: SVSM check"),
    ("kbs_rel_keylime", "KBS released request: registrar + Keylime query"),
    ("kbs_rel_total", "KBS released request: total processing"),
    ("enrolled_to_release", "enrolled -> key released"),
    ("released", "QEMU exec -> key released"),
    ("release_to_unlock", "key released -> LUKS ext4 mounted (console)"),
    ("release_to_merged", "key released -> svsm-sysext done"),
    ("merged", "QEMU exec -> svsm-sysext done (sysext usable)"),
    ("merged_guest_minus_console", "check: 'done' by guest clock - by console (s)"),
    ("guest_clock_rate", "host s per guest s (printk drift; 1 = none)"),
    ("mono_offset", "printk clock - systemd monotonic clock (s)"),
    ("debugcon_kib", "debug-port output (KiB)"),
    ("console_kib", "serial console output (KiB)"),
]


def read_tsv(path):
    out = []
    if not path.exists():
        return out
    for ln in path.read_text(errors="replace").splitlines():
        t, _, text = ln.partition("\t")
        try:
            out.append((float(t), text))
        except ValueError:
            pass
    return out


def first(lines, pattern, after=None):
    rx = re.compile(pattern)
    for t, text in lines:
        if (after is None or t >= after) and rx.search(text):
            return t, text
    return None, None


def printk_ts(lines, pattern):
    rx = re.compile(pattern)
    for t, text in lines:
        m = PRINTK.match(text)
        if m and rx.search(m.group(2)):
            return float(m.group(1)), t
    return None, None


def mtime(p):
    try:
        return os.stat(p).st_mtime
    except OSError:
        return None


def kbs_dir_epoch(name):
    try:
        return datetime.datetime.strptime(name, "%Y%m%dT%H%M%S.%fZ").replace(
            tzinfo=datetime.timezone.utc).timestamp()
    except ValueError:
        return None


def parse_kv(s):
    return dict(kv.split("=", 1) for kv in s.split() if "=" in kv)


def sub(a, b):
    return None if a is None or b is None else a - b


def analyse_boot(prefix: Path, kbs_runs: Path):
    meta = json.loads(prefix.with_suffix(".meta.json").read_text()) if prefix.with_suffix(".meta.json").exists() else {}
    con = read_tsv(Path(str(prefix) + ".console.tsv"))
    dbg = read_tsv(Path(str(prefix) + ".debugcon.tsv"))
    t0 = meta.get("qemu_exec_epoch")
    m, missing = {}, []
    if t0 is None:
        return {"missing": "qemu_exec (no @@QEMU_EXEC: run through qemu-stamp.sh)"}, meta
    con = [(t, x) for t, x in con if t >= t0 - 0.01]
    dbg = [(t, x) for t, x in dbg if t >= t0 - 0.01]

    def need(name, v):
        if v is None:
            missing.append(name)
        return v

    # --- firmware ---------------------------------------------------------------------------
    t_svsm, _ = first(con, r"\[SVSM\]")
    if t_svsm is None:
        t_svsm, _ = first(dbg, r"\[SVSM\]")
    t_fwl, _ = first(con, r"Launching Firmware")
    if t_fwl is None:
        t_fwl, _ = first(dbg, r"Launching Firmware")
    svsm = t_svsm is not None
    m["svsm_start"] = sub(t_svsm, t0)
    m["svsm_init"] = sub(t_fwl, t_svsm)
    t_dbg0 = dbg[0][0] if dbg else None
    m["fw_first_debug"] = sub(t_dbg0, t0)
    # kernel entry on the host clock: a printk line arrives at (entry + its timestamp + output delay),
    # so the smallest (arrival - timestamp) over all printk lines is the best estimate of the entry.
    # Only lines from the first seconds are used: if the guest clock runs at a slightly different rate
    # than the host's, late lines would bias the estimate. The rate itself is measured from the lower
    # envelope of (arrival - timestamp) early vs late (seen 2026-11-21: the guest's own times did not
    # line up with the host's).
    pk = [(float(PRINTK.match(x).group(1)), t) for t, x in con if PRINTK.match(x)]
    early = [t - ts for ts, t in pk if ts <= 5.0]
    t_kernel = min(early) if early else (min(t - ts for ts, t in pk) if pk else None)
    need("kernel printk lines", t_kernel)
    rate = None
    if pk and pk[-1][0] > 20:
        ts_end = pk[-1][0]
        late = [(t - ts, ts) for ts, t in pk if ts >= ts_end - 15]
        d_late, ts_late = min(late)
        if early and ts_late > 10:
            rate = 1 + (d_late - min(early)) / ts_late      # host seconds per guest second
            t_kernel = min(t - ts * rate for ts, t in pk if ts <= 5.0)   # entry, corrected for the rate
    m["guest_clock_rate"] = rate
    fw_start = t_fwl if svsm else (t_dbg0 if t_dbg0 is not None else t0)
    m["firmware"] = sub(t_kernel, fw_start)
    m["pre_kernel"] = sub(t_kernel, t0)

    # --- kernel, initrd, userspace -------------------------------------------------------------
    ts_init, _ = printk_ts(con, r"Run /init as init process")
    ts_sw, _ = printk_ts(con, r"Switching root")
    need("'Run /init' printk", ts_init)
    m["kernel"] = ts_init
    m["initrd"] = sub(ts_sw, ts_init)
    t_sw_host = t_kernel + ts_sw if (t_kernel is not None and ts_sw is not None) else None
    if t_sw_host is None:                                     # no printk stamp: use the host time of the line
        t_sw_host, _ = first(con, r"Switching root")
    t_login, _ = first(con, r"\S login:( |$)")
    need("login prompt", t_login)
    m["userspace_login"] = sub(t_login, t_sw_host)
    m["to_login"] = sub(t_login, t0)

    # --- the guest's own systemd timestamps (microseconds since kernel start) ------------------
    mgr, units = {}, {}
    for ln in meta.get("guest_block", []):
        if ln.startswith("MGR "):
            mgr = parse_kv(ln[4:])
        elif ln.startswith("UNIT "):
            kv = parse_kv(ln[5:])
            if "Id" in kv:
                units[kv["Id"]] = kv

    def us(d, k):
        try:
            v = int(d.get(k, "0"))
        except ValueError:
            return None
        return v / 1e6 if v else None

    g_initrd, g_user, g_fin = us(mgr, "InitRDTimestampMonotonic"), us(mgr, "UserspaceTimestampMonotonic"), us(mgr, "FinishTimestampMonotonic")
    m["g_initrd"] = sub(g_user, g_initrd)
    m["g_userspace_finish"] = sub(g_fin, g_user)
    # systemd's CLOCK_MONOTONIC and the printk clock do not start at the same instant (seen 2026-11-21:
    # InitRD 2.47 s vs 'Run /init' 2.97 s). Both mark the start of the initrd, so their difference is
    # the offset that turns a systemd timestamp into printk time (and with the rate into host time).
    off = (ts_init - g_initrd) if (ts_init is not None and g_initrd) else None
    m["mono_offset"] = off
    def host_of(mono):
        if mono is None or t_kernel is None:
            return None
        return t_kernel + (mono + (off or 0.0)) * (rate or 1.0)
    a_start = us(units.get("keylime-push-agent.service", {}), "ActiveEnterTimestampMonotonic")
    m["g_agent_started"] = sub(host_of(a_start), t_kernel)
    g_sysext_done = us(units.get("svsm-sysext.service", {}), "ActiveEnterTimestampMonotonic")

    # --- attestation (svsm runs) -----------------------------------------------------------------
    att = Path(str(prefix) + ".attest.log")
    ev = {}
    if att.exists():
        lines = att.read_text().splitlines()
        starts = [i for i, ln in enumerate(lines) if ln.startswith("start ")]
        for ln in lines[starts[-1] if starts else 0:]:      # only this boot's block
            p = ln.split()
            if len(p) >= 2:
                try:
                    ev.setdefault(p[0], (float(p[1]), p[2:]))
                except ValueError:
                    pass
    if ev:
        t_reg = ev.get("registered", (None,))[0]
        t_gs = ev.get("gate_start", (None,))[0]
        m["registered"] = sub(t_reg, t0)
        m["gate_start_delay"] = sub(t_gs, t_reg)
        run = Path(" ".join(ev["gate_run"][1])) if "gate_run" in ev and ev["gate_run"][1] else None
        t_enr = None
        if run and run.is_dir():
            t_n, t_e, t_r, t_g = (mtime(run / f) for f in ("nonce.bin", "evidence.tgz", "result.json", "gate.log"))
            m["gate_evidence"] = sub(t_e, t_n)
            m["gate_check"] = sub(t_r, t_e)
            m["gate_enroll"] = sub(t_g, t_r)
            gate_out = Path(str(att) + ".gate.out")
            if gate_out.exists() and "GATE: ENROLLED" in gate_out.read_text(errors="replace"):
                t_enr = t_g
            else:
                missing.append("gate did not ENROLL")
        else:
            missing.append("gate run folder")
        m["enrolled"] = sub(t_enr, t0)

        # KBS requests inside this boot
        t_end = meta.get("end_epoch", t0 + 3600)
        reqs = []
        if kbs_runs.is_dir():
            for d in sorted(kbs_runs.iterdir()):
                te = kbs_dir_epoch(d.name)
                if te is None or not (t0 <= te <= t_end):
                    continue
                try:
                    dec = json.loads((d / "decision.json").read_text())
                except (OSError, ValueError):
                    continue
                reqs.append((te, d, dec.get("result"), mtime(d / "decision.json")))
        procs = [b - a for a, _, _, b in reqs if b]
        m["kbs_proc_median"] = statistics.median(procs) if procs else None
        rel = next((r for r in reqs if r[2] == "RELEASED"), None)
        if rel:
            te, d, _, td = rel
            m["kbs_requests"] = reqs.index(rel) + 1
            t_chk, t_kl = mtime(d / "svsm-check.out"), mtime(d / "keylime-status.json")
            m["kbs_rel_check"] = sub(t_chk, te)
            m["kbs_rel_keylime"] = sub(t_kl, t_chk)
            m["kbs_rel_total"] = sub(td, te)
            m["released"] = sub(td, t0)
            m["enrolled_to_release"] = sub(td, t_enr)
        else:
            missing.append("KBS RELEASED request")
        # Prefer what the host saw on the console (no guest clock involved): systemd's status line when the
        # unit finished, and the kernel line of the LUKS container's ext4 being mounted (just after unlock).
        # The guest-clock conversion (host_of) is kept as a cross-check: on 2026-11-21 it put "merged"
        # 0.3 s BEFORE the KBS's decision in the tuned runs, so it carries an error of a few tenths.
        t_fin_con, _ = first(con, r"Finished.*svsm-sysext")
        t_ext4_con, _ = first(con, r"EXT4-fs \(dm-[0-9]+\)")
        t_merged_guest = host_of(g_sysext_done)
        t_merged = t_fin_con if t_fin_con is not None else t_merged_guest
        m["merged_source"] = "console" if t_fin_con is not None else ("guest clock" if t_merged_guest else "")
        m["release_to_unlock"] = sub(t_ext4_con, rel[3]) if rel else None
        m["merged_guest_minus_console"] = sub(t_merged_guest, t_fin_con)
        m["merged"] = sub(t_merged, t0)
        m["release_to_merged"] = sub(t_merged, rel[3]) if rel else None

    m["debugcon_kib"] = (meta.get("debugcon") or {}).get("bytes", 0) / 1024 if meta.get("debugcon") else None
    m["console_kib"] = meta.get("console_bytes", 0) / 1024
    m["missing"] = "; ".join(missing)
    m["vmpl"] = next((ln[5:].strip() for ln in meta.get("guest_block", []) if ln.startswith("VMPL ")), "")
    return m, meta


# Two-sided 97.5% quantiles of Student's t for df = 1..30; above 30 the next table rows, then 1.96.
_T975 = [12.706, 4.303, 3.182, 2.776, 2.571, 2.447, 2.365, 2.306, 2.262, 2.228, 2.201, 2.179, 2.160, 2.145,
         2.131, 2.120, 2.110, 2.101, 2.093, 2.086, 2.080, 2.074, 2.069, 2.064, 2.060, 2.056, 2.052, 2.048,
         2.045, 2.042]
_T975_MORE = [(40, 2.021), (60, 2.000), (120, 1.980)]


def t975(df: float) -> float:
    k = int(df)                       # rounding df down gives a slightly wider (conservative) interval
    if k < 1:
        return float("nan")
    if k <= 30:
        return _T975[k - 1]
    for lim, t in _T975_MORE:
        if k <= lim:
            return t
    return 1.960


def describe(vals):
    n = len(vals)
    mean = statistics.fmean(vals)
    sd = statistics.stdev(vals) if n >= 2 else None
    sem = sd / n ** 0.5 if sd is not None else None
    h = t975(n - 1) * sem if sem is not None else None
    q1, _, q3 = statistics.quantiles(vals, n=4, method="inclusive") if n >= 2 else (vals[0], None, vals[0])
    return dict(n=n, mean=mean, sd=sd, sem=sem, ci95_low=None if h is None else mean - h,
                ci95_high=None if h is None else mean + h, median=statistics.median(vals),
                q1=q1, q3=q3, min=min(vals), max=max(vals))


def compare(sa, sb):
    """b - a: difference of the means, Welch standard error and 95% CI, difference of the medians."""
    d = dict(mean_a=sa["mean"], mean_b=sb["mean"], diff=sb["mean"] - sa["mean"],
             diff_median=sb["median"] - sa["median"], se=None, ci95_low=None, ci95_high=None, df=None)
    if sa["sd"] is None or sb["sd"] is None:
        return d
    va, vb = sa["sd"] ** 2 / sa["n"], sb["sd"] ** 2 / sb["n"]
    se = (va + vb) ** 0.5
    d["se"] = se
    if se == 0:
        d.update(ci95_low=d["diff"], ci95_high=d["diff"], df=float(sa["n"] + sb["n"] - 2))
        return d
    df = (va + vb) ** 2 / (va ** 2 / (sa["n"] - 1) + vb ** 2 / (sb["n"] - 1))
    h = t975(df) * se
    d.update(ci95_low=d["diff"] - h, ci95_high=d["diff"] + h, df=df)
    return d


def fmt(v):
    return "" if v is None else (f"{v:.4f}" if isinstance(v, float) else str(v))


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("folder", type=Path)
    ap.add_argument("--kbs-runs", type=Path, default=Path.home() / "svsm_test" / "svsm-check" / "kbs-runs")
    ap.add_argument("--skip-first", action="store_true", help="drop boot 01 of every label (cold caches)")
    a = ap.parse_args()

    rows = []
    for meta_path in sorted(a.folder.glob("*-[0-9][0-9].meta.json")):
        prefix = Path(str(meta_path)[: -len(".meta.json")])
        label, _, idx = prefix.name.rpartition("-")
        if a.skip_first and idx == "01":
            continue
        m, _ = analyse_boot(prefix, a.kbs_runs)
        m.update(label=label, boot=idx)
        rows.append(m)
    if not rows:
        print(f"no <label>-NN.meta.json in {a.folder}", file=sys.stderr)
        return 1

    names = [n for n, _ in METRICS]
    with open(a.folder / "phases.csv", "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["label", "boot", "vmpl", "merged_source"] + names + ["missing"])
        for r in rows:
            w.writerow([r["label"], r["boot"], r.get("vmpl", ""), r.get("merged_source", "")] + [fmt(r.get(n)) for n in names] + [r.get("missing", "")])

    labels = sorted({r["label"] for r in rows})
    stats = {}      # (label, metric) -> dict of statistics
    for lb in labels:
        rs = [r for r in rows if r["label"] == lb]
        for n, _ in METRICS:
            vals = [r[n] for r in rs if r.get(n) is not None]
            if vals:
                stats[(lb, n)] = describe(vals)

    desc_of = dict(METRICS)
    cols = ["n", "mean", "sd", "sem", "ci95_low", "ci95_high", "median", "q1", "q3", "min", "max"]
    with open(a.folder / "stats.csv", "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["label", "metric", "description"] + cols)
        for lb in labels:
            for n, desc in METRICS:
                if (lb, n) in stats:
                    st = stats[(lb, n)]
                    w.writerow([lb, n, desc] + [fmt(st[c]) for c in cols])

    out = [f"# E27 timing summary ({a.folder.name})", "",
           "Seconds unless stated. Time zero = QEMU exec. sd = sample standard deviation; "
           "95% CI = confidence interval of the mean (Student t)." + (" Boot 01 of every label dropped (warm-up)." if a.skip_first else ""), ""]
    for lb in labels:
        rs = [r for r in rows if r["label"] == lb]
        out += [f"## {lb} (n = {len(rs)})", "",
                "| Metric | n | mean | sd | 95% CI of mean | median | q1-q3 | min-max |",
                "| --- | --- | --- | --- | --- | --- | --- | --- |"]
        for n, desc in METRICS:
            if (lb, n) not in stats:
                continue
            st = stats[(lb, n)]
            d = 4 if n in ("guest_clock_rate", "mono_offset") else 2
            g = lambda k: "" if st[k] is None else f"{st[k]:.{d}f}"
            ci = f"{g('ci95_low')} - {g('ci95_high')}" if st["ci95_low"] is not None else ""
            out.append(f"| {desc} | {st['n']} | {g('mean')} | {g('sd')} | {ci} | {g('median')} | "
                       f"{g('q1')} - {g('q3')} | {g('min')} - {g('max')} |")
        miss = sorted({x for r in rs for x in r.get("missing", "").split("; ") if x})
        if miss:
            out += ["", "Missing in some boots: " + ", ".join(miss)]
        out.append("")

    order = [lb for lb in ("plain", "nosvsm", "svsm") if lb in labels]
    if len(order) >= 2:
        names_ = {"plain": "normal VM", "nosvsm": "cVM (SEV-SNP)", "svsm": "cVM + SVSM"}
        pairs = list(zip(order, order[1:])) + ([("plain", "svsm")] if order == ["plain", "nosvsm", "svsm"] else [])
        comp = []
        for n, desc in METRICS:
            for a_, b in pairs:
                if (a_, n) in stats and (b, n) in stats:
                    comp.append((n, desc, a_, b, compare(stats[(a_, n)], stats[(b, n)])))
        with open(a.folder / "comparison.csv", "w", newline="") as f:
            w = csv.writer(f)
            w.writerow(["metric", "description", "from", "to", "mean_from", "mean_to", "diff_mean", "se_diff",
                        "ci95_low", "ci95_high", "welch_df", "diff_median"])
            for n, desc, a_, b, c in comp:
                w.writerow([n, desc, a_, b] + [fmt(c[k]) for k in
                           ("mean_a", "mean_b", "diff", "se", "ci95_low", "ci95_high", "df", "diff_median")])
        head = " | ".join(f"{names_[lb]} mean (sd)" for lb in order)
        dh = " | ".join(f"{names_[b]} - {names_[a_]}" for a_, b in pairs)
        out += ["## Comparison (means with sd; differences of the means with their 95% CI, Welch)", "",
                f"| Metric | {head} | {dh} |", "| --- |" + " --- |" * (len(order) + len(pairs))]
        for n, desc in METRICS:
            if sum((lb, n) in stats for lb in order) < 2:
                continue
            cells = [f"{stats[(lb, n)]['mean']:.2f} ({stats[(lb, n)]['sd']:.2f})"
                     if (lb, n) in stats and stats[(lb, n)]["sd"] is not None
                     else (f"{stats[(lb, n)]['mean']:.2f}" if (lb, n) in stats else "") for lb in order]
            diffs = []
            for a_, b in pairs:
                c = next((c for m_, _, x, y, c in comp if m_ == n and x == a_ and y == b), None)
                if c is None:
                    diffs.append("")
                elif c["ci95_low"] is None:
                    diffs.append(f"{c['diff']:+.2f}")
                else:
                    diffs.append(f"{c['diff']:+.2f} [{c['ci95_low']:+.2f}, {c['ci95_high']:+.2f}]")
            out.append(f"| {desc} | " + " | ".join(cells + diffs) + " |")
        out.append("")
    (a.folder / "summary.md").write_text("\n".join(out))
    print("\n".join(out))
    written = [x for x in ("phases.csv", "stats.csv", "comparison.csv", "summary.md") if (a.folder / x).exists()]
    print("wrote " + ", ".join(str(a.folder / x) for x in written))
    return 0


if __name__ == "__main__":
    sys.exit(main())
