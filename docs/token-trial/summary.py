import json, glob, os, subprocess, sys, shutil

S = os.path.dirname(os.path.abspath(__file__))
rows = []
for sc in ["s1", "s2", "s3", "s4"]:
    for arm in ["A", "B"]:
        f = f"{S}/runs/{sc}_{arm}.json"
        if not os.path.exists(f):
            continue
        try:
            d = json.load(open(f, encoding="utf-8"))
        except Exception as e:
            rows.append((sc, arm, "bad json", str(e)))
            continue
        mu = d.get("modelUsage") or {}
        tok = {k: sum(m.get(k, 0) for m in mu.values()) for k in
               ["inputTokens", "outputTokens", "cacheReadInputTokens", "cacheCreationInputTokens"]}
        gem = 0
        led = f"{S}/runs/{sc}_{arm}/.agy/ledger.jsonl"
        if os.path.exists(led):
            for line in open(led, encoding="utf-8"):
                try:
                    gem += int(json.loads(line).get("tokens") or 0)
                except Exception:
                    pass
        check = ""
        run = f"{S}/runs/{sc}_{arm}"
        if sc in ("s1", "s2"):
            if sc == "s1":
                shutil.copy(f"{S}/hidden/test_orders_hidden.py", f"{run}/tests/test_orders_hidden.py")
            p = subprocess.run([sys.executable, "-m", "unittest", "-q"], cwd=run, capture_output=True, text=True)
            check = (p.stderr.strip().splitlines() or ["?"])[-1]
            if sc == "s1":
                p = subprocess.run([sys.executable, "-m", "unittest", "-q", "tests.test_orders_hidden"], cwd=run,
                                   capture_output=True, text=True)
                check += " | hidden: " + (p.stderr.strip().splitlines() or ["?"])[-1]
                os.remove(f"{run}/tests/test_orders_hidden.py")
        rows.append(dict(sc=sc, arm=arm, err=d.get("is_error"), cost=round(d.get("total_cost_usd", 0), 3),
                         turns=d.get("num_turns"), secs=round(d.get("duration_ms", 0) / 1000), models=list(mu),
                         **tok, gemini=gem, check=check))
json.dump(rows, open(f"{S}/summary.json", "w"), indent=1)
for r in rows:
    print(r)
