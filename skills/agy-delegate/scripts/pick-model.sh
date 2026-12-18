#!/usr/bin/env bash
# Pick the most fitting (model, effort) for a task tier from what this account's plan offers.
# Usage: pick-model.sh --tier scout|trivial|simple|moderate|complex|hard [--list]
# Prints the model id on stdout and the reason on stderr.
# AGY_PICK_EXCLUDE=id1,id2 skips those exact models (a second opinion wants a different model);
#   if nothing else fits, the excluded ones are used after all.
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
# one cache per agy binary, so a test stub can never overwrite the real agy's model list
agy_id="$(command -v "$AGY" 2>/dev/null || printf '%s' "$AGY")"
cache="$cache_dir/models-$(printf '%s' "$agy_id" | cksum | cut -d' ' -f1).txt"
mkdir -p "$cache_dir"
# refresh the cached `agy models` listing after an hour (the call takes seconds)
if [ ! -s "$cache" ] || [ -n "$(find "$cache" -mmin +60 2>/dev/null)" ]; then
  # per-process temp file + atomic mv: parallel workers refresh the cache at the same time
  tmp="$(mktemp "$cache_dir/models.XXXXXX")" || exit 2
  "$AGY" models > "$tmp" 2>/dev/null && grep -q $'\t' "$tmp" && mv -f "$tmp" "$cache" || rm -f "$tmp"
fi
[ -s "$cache" ] || { echo "could not list agy models (is agy installed and signed in?)" >&2; exit 2; }

PYTHONIOENCODING=utf-8 "$PY" - "$cache" "$HERE/../config/models.json" "$tier" "$list" <<'EOF'
import json, os, sys, time
[s.reconfigure(newline="\n") for s in (sys.stdout, sys.stderr) if hasattr(s, "reconfigure")]  # Windows: no CRLF on pipes
cache, cfg_path, tier, list_only = sys.argv[1:5]
LEVELS = ["low", "medium", "high", "xhigh", "max"]

def read_cache():
    for _ in range(40):
        try: return open(cache, encoding="utf-8", errors="replace").read().splitlines()
        except PermissionError: time.sleep(0.05)  # Windows: a parallel pick is moving a fresh list over the cache
    return open(cache, encoding="utf-8", errors="replace").read().splitlines()

fams = {}  # family -> efforts it offers, in agy's listing order
for line in read_cache():
    mid = line.split("\t")[0].strip()
    fam, _, lvl = mid.rpartition("-")
    if fam and " " not in mid and lvl in LEVELS:
        fams.setdefault(fam, set()).add(lvl)

tiers = json.load(open(cfg_path, encoding="utf-8"))["tiers"]
known = {p[0] for pairs in tiers.values() for p in pairs}  # before overrides: a family the user dropped is not new
user = os.environ.get("AGY_DELEGATE_CONFIG") or os.path.expanduser("~/.agy-delegate.json")
if os.path.exists(user):
    try:
        extra = json.load(open(user, encoding="utf-8")).get("tiers", {})
        for t, pairs in extra.items():
            if t not in tiers: raise ValueError(f"unknown tier '{t}'")
            if not pairs or not all(isinstance(p, list) and len(p) == 2 and p[1] in LEVELS for p in pairs):
                raise ValueError(f"tier '{t}' must be a non-empty list of [family, effort], effort in {LEVELS}")
        tiers.update(extra)
    except Exception as e:
        print(f"ignoring {user}: {e}", file=sys.stderr)

known |= {p[0] for pairs in tiers.values() for p in pairs}
new = [f for f in fams if f.startswith("gemini-") and f not in known]
if new:
    print(f"NEW_MODEL {', '.join(new)}: agy offers it but no tier uses it; add it to ~/.agy-delegate.json or update the plugin", file=sys.stderr)

def nearest(have, want):
    w = LEVELS.index(want)
    return ([l for l in LEVELS[w::-1] if l in have] + [l for l in LEVELS[w + 1:] if l in have])[0]

EXCLUDE = {x for x in os.environ.get("AGY_PICK_EXCLUDE", "").split(",") if x}

def resolve(t, exclude=frozenset()):
    """(model, reason) for tier t, or (None, reason). --list and --tier share this."""
    if exclude:
        m, why = resolve(t)
        cands = [(f, e) for f, e in tiers[t]]
        for f, e in cands:
            if e in fams.get(f, ()) and f"{f}-{e}" not in exclude:
                return f"{f}-{e}", f"tier {t}: {f}-{e} (not {', '.join(sorted(exclude))})"
        for f, e in cands:
            if f in fams and f"{f}-{nearest(fams[f], e)}" not in exclude:
                got = nearest(fams[f], e)
                return f"{f}-{got}", f"tier {t}: {f}-{got} (nearest effort, not {', '.join(sorted(exclude))})"
        for f in fams:
            if f.startswith("gemini-") and f"{f}-{nearest(fams[f], cands[0][1])}" not in exclude:
                got = nearest(fams[f], cands[0][1])
                return f"{f}-{got}", f"tier {t}: {f}-{got} (fallback, not {', '.join(sorted(exclude))})"
        return m, (why + f"; no model other than {', '.join(sorted(exclude))} on this plan") if m else why
    cands = tiers[t]
    # 1) exact pair the plan offers, in fit order
    for f, e in cands:
        if e in fams.get(f, ()):
            return f"{f}-{e}", f"tier {t}: {f}-{e}"
    # 2) a listed family at its nearest effort
    for f, e in cands:
        if f in fams:
            got = nearest(fams[f], e)
            return f"{f}-{got}", f"tier {t}: {f} has no '{e}', using '{got}'"
    # 3) shortcut: unknown plan, take the first gemini-* family agy lists; not ranked by strength
    other = [f for f in fams if f.startswith("gemini-")]
    if other:
        got = nearest(fams[other[0]], cands[0][1])
        return f"{other[0]}-{got}", f"tier {t}: no configured family on this plan, falling back to {other[0]}-{got}; add it to ~/.agy-delegate.json"
    return None, f"no usable model; families: {', '.join(fams) or 'none'}"

if list_only:
    for f, lv in fams.items():
        print(f"{f}\t{','.join(l for l in LEVELS if l in lv)}")
    print()
    for t in tiers:
        print(f"{t}\t{resolve(t)[0] or '-'}")
    sys.exit(0)

m, why = resolve(tier, EXCLUDE)
print(why, file=sys.stderr)
if not m: sys.exit(2)
print(m)
EOF
