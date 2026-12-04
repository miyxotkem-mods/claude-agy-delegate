"""Split a transcript's Claude cost by what each API call did (delegation bookkeeping vs the rest)."""
import json, re, sys
from collections import defaultdict

P = {"input_tokens": 4e-6, "output_tokens": 20e-6, "cache_read_input_tokens": 0.2e-6, "cache_creation_input_tokens": 8e-6}
DELEG = re.compile(r"team\.sh|delegate\.sh|ledger\.sh|worktree\.sh|ask\.sh|review\.sh|pick-model|\.agy[/\\](brief|fix|plan|verify|setup|baseline)|\.agy-wt")
REVIEW = re.compile(r"verify\.sh|git (-C \S+ )?(diff|show)|review-verify")

calls = {}  # id -> [usage, set(tools), text]
for line in open(sys.argv[1], encoding="utf-8"):
    try:
        r = json.loads(line)
    except Exception:
        continue
    m = r.get("message") or {}
    if r.get("type") != "assistant" or not m.get("id") or not m.get("usage"):
        continue
    c = calls.setdefault(m["id"], [None, [], 0])
    c[0] = m["usage"]
    for b in m.get("content") or []:
        if b.get("type") == "tool_use":
            c[1].append((b["name"], json.dumps(b.get("input", {}), ensure_ascii=False)))

def cost(u):
    return sum(u.get(k, 0) * p for k, p in P.items())

agg = defaultdict(lambda: [0, 0.0, 0])  # calls, cost, output tokens
brief_chars = 0
for u, tools, _ in calls.values():
    blob = " ".join(t + " " + i for t, i in tools)
    if not tools:
        cat = "text only (answers, summaries)"
    elif DELEG.search(blob):
        cat = "delegation: briefs, team.sh, fixes, merges"
        for t, i in tools:
            if t == "Write" and ".agy" in i:
                brief_chars += len(json.loads(i).get("content", ""))
    elif REVIEW.search(blob):
        cat = "review: verify.sh, git diff/show"
    elif any(t in ("Edit", "Write", "MultiEdit") for t, _ in tools):
        cat = "Claude's own edits"
    else:
        cat = "reading, building, git, other"
    a = agg[cat]; a[0] += 1; a[1] += cost(u); a[2] += u.get("output_tokens", 0)
tot = sum(a[1] for a in agg.values())
for k, (n, c, o) in sorted(agg.items(), key=lambda x: -x[1][1]):
    print(f"{k:45s} calls={n:4d} cost=${c:6.2f} ({c / tot:5.1%}) out_tok={o}")
print(f"total ${tot:.2f}; chars Claude wrote into .agy/ files: {brief_chars} (~{brief_chars // 4} tokens)")
