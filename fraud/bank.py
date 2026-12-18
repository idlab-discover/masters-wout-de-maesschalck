#!/usr/bin/env python3
"""Bank stand-in for the thesis prototype (host side, stdlib only).
Serves a seeded synthetic batch WITHOUT labels, receives scores, then reports
how many of the injected frauds the guest flagged. Synthetic data only."""
import json, random, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8099
N, SEED = 2000, 42
rng = random.Random(SEED)
COUNTRIES = ["BE", "NL", "FR", "DE"]

# Seeded synthetic transactions with about 3 % injected fraud patterns; returns (transactions, fraud ids).
def make():
    txs, fraud = [], set()
    for i in range(N):
        typical = rng.choice([25, 40, 60, 120])
        card = rng.choice(COUNTRIES)
        t = dict(id=i, typical_amount=typical,
                 amount=round(rng.lognormvariate(0, 0.5) * typical, 2),
                 hour=rng.choice([8, 9, 10, 12, 13, 15, 17, 18, 19, 20, 21, 23]),
                 card_country=card, tx_country=card,
                 merchant_risk=rng.choices([0, 1, 2], [70, 25, 5])[0],
                 tx_last_hour=rng.choices([0, 1, 2], [80, 15, 5])[0])
        if rng.random() < 0.03:                       # injected fraud pattern
            kind = rng.choice(["takeover", "burst", "foreign"])
            if kind == "takeover":
                t.update(amount=round(typical * rng.uniform(8, 15), 2), hour=rng.randint(1, 4), merchant_risk=2)
            elif kind == "burst":
                t.update(tx_last_hour=rng.randint(6, 12), amount=round(typical * rng.uniform(2, 4), 2), merchant_risk=1)
            else:
                t.update(tx_country=rng.choice([c for c in COUNTRIES if c != card]), hour=rng.randint(0, 5),
                         amount=round(typical * rng.uniform(4, 9), 2), merchant_risk=2)
            fraud.add(i)
        txs.append(t)
    return txs, fraud

TXS, FRAUD = make()

# GET /batch hands out the unlabelled batch; POST /scores reports what the guest caught.
class H(BaseHTTPRequestHandler):
    # Serve the batch without labels.
    def do_GET(self):
        if self.path != "/batch":
            return self.send_error(404)
        b = json.dumps(TXS).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    # Compare the guest's flags with the injected frauds and print the result.
    def do_POST(self):
        if self.path != "/scores":
            return self.send_error(404)
        sc = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        flagged = {s["id"] for s in sc if s["flagged"]}
        tp = len(flagged & FRAUD); fp = len(flagged - FRAUD)
        print(f"received {len(sc)} scores | injected frauds {len(FRAUD)} | caught {tp} | "
              f"false alarms {fp} | missed {len(FRAUD)-tp}", flush=True)
        self.send_response(200); self.send_header("Content-Length", "0"); self.end_headers()
    # Silence the per-request log.
    def log_message(self, *a): pass

print(f"bank on 127.0.0.1:{PORT}, {N} txs, {len(FRAUD)} injected frauds (seed {SEED})", flush=True)
HTTPServer(("127.0.0.1", PORT), H).serve_forever()
