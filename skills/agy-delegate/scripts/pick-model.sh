#!/usr/bin/env bash
# Pick the best agy model this account has for a role and effort.
# Usage: pick-model.sh --role build|scout --effort low|medium|high|xhigh [--list]
# Prints the model id on stdout; a note on stderr when the effort was adjusted.
# Exit: 0 ok · 1 usage · 2 no usable model / agy failed
set -uo pipefail

AGY="${AGY:-agy}"
HERE="$(cd "$(dirname "$0")" && pwd)"
role="build" effort="medium" list=""
while [ $# -gt 0 ]; do
  case "$1" in
    --role) role="$2"; shift 2 ;;
    --effort) effort="$2"; shift 2 ;;
    --list) list=1; shift ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done
case "$role" in build|scout) ;; *) echo "bad role: $role" >&2; exit 1 ;; esac
case "$effort" in low|medium|high|xhigh) ;; *) echo "bad effort: $effort" >&2; exit 1 ;; esac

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

PYTHONIOENCODING=utf-8 "$PY" - "$cache" "$HERE/../config/models.json" "$role" "$effort" "$list" <<'EOF'
import json, os, sys
cache, cfg_path, role, want, list_only = sys.argv[1:6]
LEVELS = ["low", "medium", "high", "xhigh", "max"]

fams = {}  # family -> set of efforts, in agy's listing order
for line in open(cache, encoding="utf-8", errors="replace"):
    mid = line.split("\t")[0].strip()
    if not mid or " " in mid:
        continue
    fam, _, lvl = mid.rpartition("-")
    if fam and lvl in LEVELS:
        fams.setdefault(fam, set()).add(lvl)

cfg = json.load(open(cfg_path, encoding="utf-8"))
user = os.path.expanduser("~/.agy-delegate.json")
if os.path.exists(user):
    cfg.update(json.load(open(user, encoding="utf-8")))
env = os.environ.get("AGY_DELEGATE_" + role.upper())
prefer = [f.strip() for f in env.split(",")] if env else cfg.get(role, [])

if list_only:
    for f, lv in fams.items():
        print(f"{f}\t{','.join(l for l in LEVELS if l in lv)}\t{'preferred #' + str(prefer.index(f) + 1) if f in prefer else ''}")
    sys.exit(0)

# shortcut: unknown families fall back to the first gemini-* in agy's order, not ranked by strength
order = [f for f in prefer if f in fams] or [f for f in fams if f.startswith("gemini-")]
if not order:
    print(f"no usable model for role {role}; families: {', '.join(fams) or 'none'}", file=sys.stderr)
    sys.exit(2)
fam, have = order[0], fams[order[0]]
w = LEVELS.index(want)
# exact, else nearest lower, else nearest higher
cands = [l for l in LEVELS[w::-1] if l in have] + [l for l in LEVELS[w + 1:] if l in have]
got = cands[0]
if got != want:
    print(f"note: {fam} has no '{want}', using '{got}'", file=sys.stderr)
print(f"{fam}-{got}")
EOF
