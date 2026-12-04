"""Claude token/cost/time of a Claude Code transcript; prices fitted from the token trial JSONs."""
import json, sys, glob, os
from datetime import datetime
import numpy as np  # noqa: only for the least-squares price fit

TRIAL = sys.argv[1]   # dir with s*_?.json from claude -p
TRANSCRIPT = sys.argv[2]
KEYS = ["inputTokens", "outputTokens", "cacheReadInputTokens", "cacheCreationInputTokens"]

# 1. effective $/token per class, fitted from runs where the CLI reported total_cost_usd
A, b = [], []
for f in glob.glob(os.path.join(TRIAL, "s*_?.json")):
    d = json.load(open(f, encoding="utf-8"))
    for m in d["modelUsage"].values():
        A.append([m.get(k, 0) for k in KEYS]); b.append(m["costUSD"])
price, *_ = np.linalg.lstsq(np.array(A, float), np.array(b, float), rcond=None)
fit_err = max(abs(np.array(A) @ price - b) / np.array(b))
print("price per Mtok:", dict(zip(KEYS, (price * 1e6).round(3))), f"max fit error {fit_err:.1%}")

# 2. sum usage of the transcript, last row per message id (streamed rows repeat usage)
msgs, times, user_turns = {}, [], 0
for line in open(TRANSCRIPT, encoding="utf-8"):
    try:
        r = json.loads(line)
    except Exception:
        continue
    ts = r.get("timestamp")
    if ts:
        times.append(datetime.fromisoformat(ts.replace("Z", "+00:00")))
    if r.get("type") == "user" and isinstance(r.get("message", {}).get("content"), str):
        user_turns += 1
    m = r.get("message") or {}
    if r.get("type") == "assistant" and m.get("usage") and m.get("id"):
        msgs[m["id"]] = (m.get("model"), m["usage"])
tot = {}
for model, u in msgs.values():
    t = tot.setdefault(model, dict.fromkeys(KEYS, 0))
    t["inputTokens"] += u.get("input_tokens", 0)
    t["outputTokens"] += u.get("output_tokens", 0)
    t["cacheReadInputTokens"] += u.get("cache_read_input_tokens", 0)
    t["cacheCreationInputTokens"] += u.get("cache_creation_input_tokens", 0)
times.sort()
active = sum(min((b_ - a).total_seconds(), 300) for a, b_ in zip(times, times[1:]))  # gaps >5 min = idle
out = {"api_calls": len(msgs), "user_prompts": user_turns, "by_model": tot,
       "wall_hours": round((times[-1] - times[0]).total_seconds() / 3600, 2), "active_hours": round(active / 3600, 2),
       "price_per_mtok": dict(zip(KEYS, (price * 1e6).round(3).tolist()))}
cost = 0
for model, t in tot.items():
    c = sum(t[k] * p for k, p in zip(KEYS, price))
    out.setdefault("cost_by_model", {})[model] = round(c, 2); cost += c
    out.setdefault("cost_share", {})[model] = {k: round(t[k] * p, 2) for k, p in zip(KEYS, price)}
out["cost_usd_est"] = round(cost, 2)
print(json.dumps(out, indent=1))
