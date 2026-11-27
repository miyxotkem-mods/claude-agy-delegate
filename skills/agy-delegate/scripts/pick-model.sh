#!/usr/bin/env bash
# Pick the most fitting (model, effort) for a task tier from what this account's plan offers.
# Usage: pick-model.sh --tier scout|trivial|simple|moderate|complex|hard [--list]
# Prints the model id on stdout and the reason on stderr.
# Exit: 0 ok · 1 usage · 2 no usable model / agy failed
set -uo pipefail

AGY="${AGY:-agy}"
HERE="$(cd "$(dirname "$0")" && pwd)"
tier="" list=""
while [ $# -gt 0 ]; do
  case "$1" in
    --tier) tier="$2"; shift 2 ;;
    --list) list=1; shift ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done
case "$tier$list" in scout|trivial|simple|moderate|complex|hard|1) ;; *) echo "usage: pick-model.sh --tier scout|trivial|simple|moderate|complex|hard [--list]" >&2; exit 1 ;; esac

PY=""
for p in python3 python; do "$p" -c "" 2>/dev/null && { PY="$p"; break; }; done
[ -n "$PY" ] || { echo "python is required" >&2; exit 1; }

cache_dir="${AGY_DELEGATE_CACHE:-$HOME/.cache/agy-delegate}"
cache="$cache_dir/models.txt"
mkdir -p "$cache_dir"
# refresh the cached `agy models` listing after an hour (the call takes seconds)
if [ ! -s "$cache" ] || [ -n "$(find "$cache" -mmin +60 2>/dev/null)" ]; then
  "$AGY" models > "$cache.tmp" 2>/dev/null && grep -q $'\t' "$cache.tmp" && mv "$cache.tmp" "$cache" || rm -f "$cache.tmp"
fi
[ -s "$cache" ] || { echo "could not list agy models (is agy installed and signed in?)" >&2; exit 2; }

PYTHONIOENCODING=utf-8 "$PY" - "$cache" "$HERE/../config/models.json" "$tier" "$list" <<'EOF'
import json, os, sys
cache, cfg_path, tier, list_only = sys.argv[1:5]
LEVELS = ["low", "medium", "high", "xhigh", "max"]

fams = {}  # family -> efforts it offers, in agy's listing order
for line in open(cache, encoding="utf-8", errors="replace"):
    mid = line.split("\t")[0].strip()
    fam, _, lvl = mid.rpartition("-")
    if fam and " " not in mid and lvl in LEVELS:
        fams.setdefault(fam, set()).add(lvl)

tiers = json.load(open(cfg_path, encoding="utf-8"))["tiers"]
user = os.environ.get("AGY_DELEGATE_CONFIG") or os.path.expanduser("~/.agy-delegate.json")
if os.path.exists(user):
    tiers.update(json.load(open(user, encoding="utf-8")).get("tiers", {}))

def show(t):
    return next((f"{f}-{e}" for f, e in tiers[t] if e in fams.get(f, ())), "-")

if list_only:
    for f, lv in fams.items():
        print(f"{f}\t{','.join(l for l in LEVELS if l in lv)}")
    print()
    for t in tiers:
        print(f"{t}\t{show(t)}")
    sys.exit(0)

cands = tiers[tier]
def nearest(have, want):
    w = LEVELS.index(want)
    return ([l for l in LEVELS[w::-1] if l in have] + [l for l in LEVELS[w + 1:] if l in have])[0]

# 1) exact pair the plan offers, in fit order
for f, e in cands:
    if e in fams.get(f, ()):
        print(f"tier {tier}: {f}-{e}", file=sys.stderr)
        print(f"{f}-{e}"); sys.exit(0)
# 2) a listed family at its nearest effort
for f, e in cands:
    if f in fams:
        got = nearest(fams[f], e)
        print(f"tier {tier}: {f} has no '{e}', using '{got}'", file=sys.stderr)
        print(f"{f}-{got}"); sys.exit(0)
# 3) shortcut: unknown plan, take the first gemini-* family agy lists; not ranked by strength
other = [f for f in fams if f.startswith("gemini-")]
if other:
    got = nearest(fams[other[0]], cands[0][1])
    print(f"tier {tier}: no configured family on this plan, falling back to {other[0]}-{got}; add it to ~/.agy-delegate.json", file=sys.stderr)
    print(f"{other[0]}-{got}"); sys.exit(0)
print(f"no usable model; families: {', '.join(fams) or 'none'}", file=sys.stderr)
sys.exit(2)
EOF
