#!/usr/bin/env python3
"""Toy fraud scorer (thesis prototype). Pulls a synthetic batch from the bank,
scores it with the weights in model.json, posts the scores back.
Outbound connections only; stdlib only."""
import argparse, json, math, sys, urllib.request

def features(t):
    f = {}
    f["amount_ratio"] = min(t["amount"] / max(t["typical_amount"], 1), 20) / 20
    f["night"] = 1.0 if t["hour"] < 6 else 0.0
    f["country_mismatch"] = 1.0 if t["card_country"] != t["tx_country"] else 0.0
    f["merchant_risk"] = t["merchant_risk"] / 2
    f["velocity"] = min(t["tx_last_hour"], 10) / 10
    return f

def score(m, t):
    z = m["bias"] + sum(m["weights"].get(k, 0) * v for k, v in features(t).items())
    return 1 / (1 + math.exp(-z))

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bank", default="10.0.2.2:8099")
    ap.add_argument("--model", default="/usr/share/fraudscore/model.json")
    a = ap.parse_args()
    with open(a.model) as fh:
        m = json.load(fh)
    with urllib.request.urlopen(f"http://{a.bank}/batch", timeout=30) as r:
        txs = json.load(r)
    out = []
    for t in txs:
        s = score(m, t)
        out.append({"id": t["id"], "score": round(s, 4), "flagged": s >= m["threshold"]})
    req = urllib.request.Request(f"http://{a.bank}/scores", data=json.dumps(out).encode(),
                                 headers={"Content-Type": "application/json"}, method="POST")
    urllib.request.urlopen(req, timeout=30).close()
    print(f"fraudscore model={m['version']} scored={len(txs)} flagged={sum(o['flagged'] for o in out)}")

if __name__ == "__main__":
    sys.exit(main())
