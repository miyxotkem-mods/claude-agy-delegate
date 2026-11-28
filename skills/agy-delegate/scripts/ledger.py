"""Per-repo ledger of delegate rounds: <repo>/.agy/ledger.jsonl (one JSON object per line).

  ledger.sh stats REPO     rounds, tokens and time per tier and per model

Rows (written by delegate.sh): {"type":"round", name, round, tier, model, role, exit, seconds, tokens,
report_status, ts}. role is worker, reviewer (review.sh) or asker (ask.sh).
"""
import json, os, sys, time

[s.reconfigure(newline="\n") for s in (sys.stdout, sys.stderr) if hasattr(s, "reconfigure")]  # Windows: no CRLF on pipes

TIERS = ["scout", "trivial", "simple", "moderate", "complex", "hard"]


def read(path):
    rows = []
    if os.path.isfile(path):
        for line in open(path, encoding="utf-8", errors="replace"):
            try:
                r = json.loads(line)
            except ValueError:
                continue
            if isinstance(r, dict) and r.get("type", "round") == "round":
                r.setdefault("name", r.get("phase"))   # v1.6 rows used "phase"
                rows.append(r)
    return rows


def append(path, row):
    row = dict(row, ts=time.strftime("%Y-%m-%dT%H:%M:%S"))
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    with open(path, "a", encoding="utf-8", newline="\n") as f:  # one short write per row: safe for parallel appends
        f.write(json.dumps(row, ensure_ascii=False) + "\n")


def table(rows, key, order=None):
    by = {}
    for r in rows:
        k = r.get(key) or "-"
        m = by.setdefault(k, [0, 0, 0, 0])
        m[0] += 1
        m[1] += int(r.get("tokens") or 0)
        m[2] += int(r.get("seconds") or 0)
        m[3] += int(r.get("exit") or 0) in (2, 3)
    keys = [k for k in (order or []) if k in by] + sorted(k for k in by if k not in (order or []))
    for k in keys:
        n, tok, sec, fail = by[k]
        print(f"{k}\t{n}\t{tok}\t{sec // max(n, 1)}\t{fail}")


def stats(path):
    rows = read(path)
    if not rows:
        print(f"no rounds logged in {path}")
        return
    print("tier\trounds\ttokens\tavg_seconds\tagy_failures   (worker rounds)")
    table([r for r in rows if r.get("role", "worker") == "worker"], "tier", TIERS)
    print()
    print("model\trounds\ttokens\tavg_seconds\tagy_failures   (all rounds)")
    table(rows, "model")
    print()
    print("role\trounds\ttokens\tavg_seconds\tagy_failures")
    table(rows, "role", ["worker", "reviewer", "asker"])


if __name__ == "__main__":
    a = sys.argv[1:]
    if len(a) == 2 and a[0] == "stats":
        stats(a[1])
    else:
        sys.exit(__doc__.strip())
