"""Per-repo ledger of delegate rounds and review verdicts: <repo>/.agy/ledger.jsonl (one JSON object per line).

  ledger.sh verdict REPO NAME pass|fail [--round N]   Claude's review verdict (default: the latest round)
  ledger.sh stats   REPO                              first-round pass rate per tier, cost per model
  ledger.sh advise  REPO TIER                         tier to start at, from this repo's history

Rows: {"type":"round", name, round, tier, model, role, exit, seconds, tokens, report_status, ts}
      (role "reviewer" rows count in cost stats only, not in tier pass rates)
      {"type":"verdict", name, round, verdict:"pass"|"fail", implied, ts}
A fix round (round N+1) implies round N failed review; `team.sh merge` records a pass.
Advice: a tier whose first rounds passed review less than half the time (at least AGY_ADVICE_MIN tasks,
default 3) starts one tier up, repeated while the next tier is just as bad; never above hard, never for scout.
"""
import json, os, sys, time
[s.reconfigure(newline="\n") for s in (sys.stdout, sys.stderr) if hasattr(s, "reconfigure")]  # Windows: no CRLF on pipes

TIERS = ["trivial", "simple", "moderate", "complex", "hard"]


def read(path):
    rows = []
    if os.path.isfile(path):
        for line in open(path, encoding="utf-8", errors="replace"):
            try:
                r = json.loads(line)
            except ValueError:
                continue
            if isinstance(r, dict):
                r.setdefault("type", "round")
                r.setdefault("name", r.get("phase"))   # v1.6 rows used "phase"
                rows.append(r)
    return rows


def append(path, row):
    row = dict(row, ts=time.strftime("%Y-%m-%dT%H:%M:%S"))
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    with open(path, "a", encoding="utf-8", newline="\n") as f:  # one short write per row: safe enough for parallel appends
        f.write(json.dumps(row, ensure_ascii=False) + "\n")


def tasks(rows):
    """Group rows into tasks: a round-1 row starts a new task for its name; later rows attach to it."""
    cur, out = {}, []
    for r in rows:
        if r["type"] == "round" and r.get("role", "worker") != "worker":
            continue
        n = r.get("name")
        if r["type"] == "round":
            if int(r.get("round") or 1) == 1 or n not in cur:
                cur[n] = dict(name=n, rounds=[], verdicts={})
                out.append(cur[n])
            cur[n]["rounds"].append(r)
        elif r["type"] == "verdict" and n in cur:
            rnd = int(r.get("round") or 0)
            prev = cur[n]["verdicts"].get(rnd)
            if prev is None or not r.get("implied") or prev.get("implied"):  # explicit beats implied
                cur[n]["verdicts"][rnd] = r
    for t in out:
        t["tier"] = t["rounds"][0].get("tier")
        v = t["verdicts"].get(int(t["rounds"][0].get("round") or 1))
        t["first"] = v.get("verdict") if v else None
    return out


def first_pass(ts, tier):
    known = [t for t in ts if t["tier"] == tier and t["first"] in ("pass", "fail")]
    return sum(t["first"] == "pass" for t in known), len(known)


def advise(path, tier):
    if tier not in TIERS:
        return tier, ""
    ts, need = tasks(read(path)), int(os.environ.get("AGY_ADVICE_MIN", "3"))
    start, why = tier, []
    while tier != "hard":
        ok, n = first_pass(ts, tier)
        if n < need or ok * 2 >= n:
            break
        why.append(f"{tier}: {ok}/{n} first rounds passed review")
        tier = TIERS[TIERS.index(tier) + 1]
    return tier, ("; ".join(why) + f" on this repo -> starting at {tier}") if tier != start else ""


def verdict(path, name, v, rnd=None, implied=False):
    if v not in ("pass", "fail"):
        sys.exit("verdict must be pass or fail")
    if rnd is None:
        rs = [r for r in read(path) if r["type"] == "round" and r.get("name") == name]
        if not rs:
            sys.exit(f"no rounds for '{name}' in {path}")
        rnd = int(rs[-1].get("round") or 1)
    append(path, dict(type="verdict", name=name, round=int(rnd), verdict=v, implied=implied))
    return rnd


def stats(path):
    rows = read(path)
    ts = tasks(rows)
    print("tier\ttasks\tfirst_pass\tavg_rounds\ttokens")
    for tier in ["scout"] + TIERS:
        tt = [t for t in ts if t["tier"] == tier]
        if not tt:
            continue
        ok, n = first_pass(ts, tier)
        rate = f"{ok}/{n}" if n else "-"
        rounds = sum(len(t["rounds"]) for t in tt) / len(tt)
        tok = sum(int(r.get("tokens") or 0) for t in tt for r in t["rounds"])
        print(f"{tier}\t{len(tt)}\t{rate}\t{rounds:.1f}\t{tok}")
    print()
    print("model\trounds\ttokens\tavg_seconds\tagy_failures")
    by = {}
    for r in rows:
        if r["type"] != "round":
            continue
        m = by.setdefault(r.get("model") or "-", [0, 0, 0, 0])
        m[0] += 1; m[1] += int(r.get("tokens") or 0); m[2] += int(r.get("seconds") or 0)
        m[3] += int(r.get("exit") or 0) in (2, 3)
    for k, (n, tok, sec, fail) in sorted(by.items()):
        print(f"{k}\t{n}\t{tok}\t{sec // max(n, 1)}\t{fail}")


if __name__ == "__main__":
    a = sys.argv[1:]
    if len(a) < 2:
        sys.exit(__doc__.strip())
    cmd, path = a[0], a[1]
    if cmd == "advise" and len(a) == 3:
        t, why = advise(path, a[2])
        print(t)
        if why:
            print(why, file=sys.stderr)
    elif cmd == "verdict" and len(a) >= 4:
        rnd = int(a[a.index("--round") + 1]) if "--round" in a else None
        implied = "--implied" in a
        print(f"VERDICT {a[2]} round {verdict(path, a[2], a[3], rnd, implied)}: {a[3]}")
    elif cmd == "stats":
        stats(path)
    elif cmd == "log" and len(a) >= 3:
        row = {}
        for kv in a[2:]:
            k, _, v = kv.partition("=")
            try:
                row[k] = json.loads(v)
            except ValueError:
                row[k] = v
        append(path, row)
    else:
        sys.exit(__doc__.strip())
