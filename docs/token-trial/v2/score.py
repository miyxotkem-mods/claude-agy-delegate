"""Score every run in RUNS: tokens on the Claude and Gemini side, time, and a quality check per scenario.
usage: python score.py [RUNS]   -> RUNS/results.json and a table on stdout"""
import glob, json, os, re, shutil, subprocess, sys

S = os.path.dirname(os.path.abspath(__file__))
RUNS = sys.argv[1] if len(sys.argv) > 1 else os.path.join(S, "runs")
H = os.path.join(S, "hidden")

MUTANTS = [  # (file, old, new) for S6: a good suite fails on each
    ("pricing.py", "if qty >= BULK_QTY", "if qty > BULK_QTY"),
    ("pricing.py", "(1 - BULK_DISCOUNT)", "(1 + BULK_DISCOUNT)"),
    ("pricing.py", "total = round(total *", "total = int(total *"),
    ("pricing.py", '"food": 0.05', '"food": 0.5'),
    ("pricing.py", '"books": 0.0', '"books": 0.01'),
    ("pricing.py", "return round(amount_cents", "return int(amount_cents"),
    ("inventory.py", "< qty:", "<= qty:"),
    ("inventory.py", "self.stock[sku] -= qty", "self.stock[sku] -= 1"),
    ("inventory.py", "self.stock.get(sku, 0) + qty", "self.stock.get(sku, 0) + 1"),
    ("inventory.py", "return self.stock.get(sku, 0)", "return self.stock[sku]"),
    ("inventory.py", "self.stock = dict(stock)", "self.stock = stock"),
    ("models.py", "if qty <= 0", "if qty < 0"),
    ("models.py", "line.qty += qty", "line.qty = qty"),
    ("models.py", "                return\n", "                pass\n"),
]
API_NAMES = ["Product", "Line", "Cart", "add", "Inventory", "available", "take", "put_back", "OutOfStock",
             "line_subtotal", "line_tax", "TAX_RATES", "BULK_QTY", "BULK_DISCOUNT"]


def unittest_run(repo, target=None):
    cmd = [sys.executable, "-m", "unittest", "-q"] + ([target] if target else [])
    p = subprocess.run(cmd, cwd=repo, capture_output=True, text=True, timeout=300)
    m = re.search(r"Ran (\d+) test", p.stderr); n = int(m.group(1)) if m else 0
    bad = sum(int(x) for x in re.findall(r"(?:failures|errors)=(\d+)", p.stderr))
    if p.returncode and not bad:
        bad = n or 1
    return n - bad, n


def hidden(repo, name):
    dst = os.path.join(repo, "tests", name)
    shutil.copy(os.path.join(H, name), dst)
    try:
        return unittest_run(repo, "tests." + name[:-3])
    finally:
        os.remove(dst)


def mutation(repo):
    if not os.path.exists(os.path.join(repo, "tests", "test_core_full.py")):
        return 0, len(MUTANTS)
    killed = 0
    for f, old, new in MUTANTS:
        path = os.path.join(repo, "shop", f); src = open(path, encoding="utf-8").read()
        if old not in src:
            continue
        open(path, "w", encoding="utf-8").write(src.replace(old, new, 1))
        try:
            ok, n = unittest_run(repo, "tests.test_core_full")
            killed += ok < n
        finally:
            open(path, "w", encoding="utf-8").write(src)
    return killed, len(MUTANTS)


def quality(sc, repo, text):
    t = text or ""
    if sc == "s1":
        o = unittest_run(repo); h = hidden(repo, "test_orders_hidden.py")
        return f"own {o[0]}/{o[1]} | hidden {h[0]}/{h[1]}", h[0] == h[1] and o[0] == o[1] > 0
    if sc == "s2":
        o = unittest_run(repo); return f"tests {o[0]}/{o[1]}", o[0] == o[1] > 0
    if sc == "s3":
        facts = [bool(re.search(r"CONTROL_FILES_RESTORED", t)), bool(re.search(r"CONTROL_FILE_REJECTED", t)),
                 bool(re.search(r"\b(exit(\s+code)?|rc)\W{0,4}6\b|\b6\b.{0,20}exit", t, re.I))]
        return f"facts {sum(facts)}/3", all(facts)
    if sc == "s4":
        bugs = [bool(re.search(r"\beval\b", t)), bool(re.search(r"paginat|page\s*\*|off[- ]by[- ]one", t, re.I)),
                bool(re.search(r"ZeroDivision|divi\w* by zero|empty", t, re.I))]
        return f"planted bugs {sum(bugs)}/3", all(bugs)
    if sc == "s5":
        o = unittest_run(repo); h = hidden(repo, "test_s5_hidden.py")
        return f"own {o[0]}/{o[1]} | hidden {h[0]}/{h[1]}", h[0] == h[1] and o[0] == o[1] > 0
    if sc == "s6":
        o = unittest_run(repo); k = mutation(repo)
        return f"tests {o[0]}/{o[1]} | mutants killed {k[0]}/{k[1]}", o[0] == o[1] > 0
    if sc == "s7":
        p = os.path.join(repo, "docs", "API.md")
        if not os.path.exists(p):
            return "no docs/API.md", False
        d = open(p, encoding="utf-8").read(); c = sum(bool(re.search(r"\b%s\b" % n, d)) for n in API_NAMES)
        return f"names {c}/{len(API_NAMES)} | {len(d.splitlines())} lines", c == len(API_NAMES)
    if sc == "s8":
        o = unittest_run(repo); h = hidden(repo, "test_s8_hidden.py")
        return f"own {o[0]}/{o[1]} | hidden {h[0]}/{h[1]}", h[0] == h[1] and o[0] == o[1] > 0


def gemini_usage(repo):
    u = dict(input=0, output=0, thinking=0, cache_read=0, total=0); models = []
    for f in sorted(glob.glob(os.path.join(repo, ".agy", "run-*.json"))):
        try:
            d = json.load(open(f, encoding="utf-8"))
        except Exception:
            continue
        x = d.get("usage") or {}
        for k in ("input", "output", "thinking", "cache_read", "total"):
            u[k] += x.get(k + "_tokens", 0) or 0
    led = os.path.join(repo, ".agy", "ledger.jsonl")
    if os.path.exists(led):
        for line in open(led, encoding="utf-8"):
            try:
                r = json.loads(line)
                models.append(f"{r.get('tier')}->{r.get('model')}")
            except Exception:
                pass
    return u, models


rows = []
for f in sorted(glob.glob(os.path.join(RUNS, "s*_*.json"))):
    rid = os.path.basename(f)[:-5]; sc, arm = rid.split("_")[:2]; repo = os.path.join(RUNS, rid)
    try:
        d = json.load(open(f, encoding="utf-8"))
    except Exception as e:
        rows.append(dict(id=rid, sc=sc, arm=arm, error=f"bad json: {e}")); continue
    r = dict(id=rid, sc=sc, arm=arm)
    if arm == "C":
        x = d.get("usage") or {}
        r.update(gemini_models=[rid.split("_", 2)[2]], gemini={k: x.get(k + "_tokens", 0) for k in
                 ("input", "output", "thinking", "cache_read", "total")}, secs=round(d.get("duration_seconds") or 0),
                 status=d.get("status"), claude=None)
        text = d.get("response") or ""
    else:
        mu = d.get("modelUsage") or {}
        r["claude"] = dict(cost_usd=round(d.get("total_cost_usd", 0), 3), turns=d.get("num_turns"),
                           models={m: dict(input=v.get("inputTokens", 0), output=v.get("outputTokens", 0),
                                           cache_read=v.get("cacheReadInputTokens", 0),
                                           cache_write=v.get("cacheCreationInputTokens", 0),
                                           cost=round(v.get("costUSD", 0), 3)) for m, v in mu.items()})
        r["secs"] = round(d.get("duration_ms", 0) / 1000); r["status"] = "error" if d.get("is_error") else "ok"
        r["gemini"], r["gemini_models"] = gemini_usage(repo)
        text = d.get("result") or ""
    try:
        r["check"], r["passed"] = quality(sc, repo, text)
    except Exception as e:
        r["check"], r["passed"] = f"check failed: {e}", False
    rows.append(r)
json.dump(rows, open(os.path.join(RUNS, "results.json"), "w", encoding="utf-8"), indent=1)
for r in rows:
    c = r.get("claude") or {}
    out = sum(m["output"] for m in (c.get("models") or {}).values())
    print(f"{r['id']:28s} claude=${c.get('cost_usd', 0):<6} out={out:<6} turns={c.get('turns', '-')!s:4} "
          f"gemini={(r.get('gemini') or {}).get('total', 0):<7} {','.join(r.get('gemini_models') or [])[:60]:60s} "
          f"{r.get('secs')}s  {r.get('check')} {'PASS' if r.get('passed') else 'FAIL'}")
