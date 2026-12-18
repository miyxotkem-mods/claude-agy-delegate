"""Score runs of run.sh.  usage: python score.py RUNS"""
import glob, json, os, re, shutil, subprocess, sys
S = os.path.dirname(os.path.abspath(__file__)); RUNS = sys.argv[1]
PRICE = {"carbon": (4, 20, .2), "neon": (3, 15, .15), "hydrogen": (1.5, 7.5, .075), "helium": (1.5, 7.5, .075)}  # $/Mtok in, out, cached (2026-12)
BUGS = {"truncated price": "float(text) * 100", "mutable default": "seen=[]", "lost last batch": "len(rows) - 1", "sql injection": "SELECT id, total",
        "path traversal": "os.path.join(EXPORT_DIR, name)", "naive/utc time": "datetime.now() >", "timing compare": "given == expected",
        "remove while iterating": "orders.remove(order)", "swallowed write error": "        pass"}

def tests(repo, target=None):
    p = subprocess.run([sys.executable, "-m", "unittest", "-q"] + ([target] if target else []), cwd=repo, capture_output=True, text=True, timeout=300)
    n = int((re.search(r"Ran (\d+) test", p.stderr) or [0, 0])[1]); bad = len(set(re.findall(r"^(?:FAIL|ERROR): (\S+)", p.stderr, re.M)))
    return f"{n - bad}/{n}" if n else "0/0"

if __name__ == "__main__":
    for f in sorted(glob.glob(os.path.join(RUNS, "*_*.json"))):
        i = os.path.basename(f)[:-5]; t, m, n = i.split("_"); repo = os.path.join(RUNS, i)
        try: d = json.load(open(f, encoding="utf-8"))
        except ValueError: print(i, "NO JSON"); continue
        u = d.get("usage") or {}; p = next(v for k, v in PRICE.items() if k in m)
        usd = (u.get("input_tokens", 0) * p[0] + u.get("output_tokens", 0) * p[1] + u.get("cache_read_tokens", 0) * p[2]) / 1e6
        if t == "r1":
            src = open(os.path.join(S, "review_me.py"), encoding="utf-8").read().splitlines()
            fs = (d.get("structured_output") or {}).get("findings") or []
            at = [[int(x) for x in re.findall(r"\d+", str(g.get("line", "")))] for g in fs]  # "32" or a range "51-56"
            at = [(min(a), max(a)) for a in at if a and max(a) - min(a) < 20]  # a whole-file range names no bug
            hit = [b for b, s in BUGS.items() if any(lo - 3 <= k <= hi + 3 for k, l in enumerate(src, 1) if s in l for lo, hi in at)]
            res = f"bugs {len(hit)}/9 findings {len(fs)} missed {sorted(set(BUGS) - set(hit))}"
        else:
            ref = {"m1": "schedule", "m2": "refunds"}[t]; own = tests(repo)
            shutil.copy(os.path.join(S, "ref", ref + ".py"), os.path.join(repo, "tests", f"ref_{ref}.py")); shutil.copy(os.path.join(S, "hidden", f"test_{t}_hidden.py"), os.path.join(repo, "tests"))
            res = f"hidden {tests(repo, f'tests.test_{t}_hidden')} own {own}"
            os.remove(os.path.join(repo, "tests", f"ref_{ref}.py")); os.remove(os.path.join(repo, "tests", f"test_{t}_hidden.py"))
        print(f"{i:32} {d.get('status')} {round(d.get('duration_seconds') or 0):4}s {u.get('total_tokens', 0):7} tok ${usd:.3f}  {res}")
