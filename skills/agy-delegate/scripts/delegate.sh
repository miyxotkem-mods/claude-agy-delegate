#!/usr/bin/env bash
# Run one agy round and print a compact, parseable summary.
# Usage: delegate.sh --repo DIR --name NAME --brief FILE --tier scout|trivial|simple|moderate|complex|hard
#                    [--model ID] [--resume CONVERSATION_ID] [--round N]
#                    [--timeout 30m] [--edits-only] [--read-only] [--log-dir DIR]
# Model: --model wins; else pick-model.sh picks the most fitting (model, effort) for --tier on this plan.
# --read-only: the run must leave the working tree and HEAD untouched (scout runs); checked after the run.
# Prints base=<sha> (HEAD before the run): review with `git diff <base>` so commits made by the worker still show.
# Exit: 0 ok · 1 usage · 2 agy failed/timed out · 3 no valid structured report
#       6 worker changed Claude's control files (.agy/verify*.cmd, setup.cmd) · 7 --read-only run changed files
set -uo pipefail

AGY="${AGY:-agy}"                      # override for tests
HERE="$(cd "$(dirname "$0")" && pwd)"
SCHEMA="$HERE/../schemas/report.schema.json"

repo="" name="" brief="" tier="" resume="" round=1 tmo="30m" mode=() model="" logdir="" ro=""
while [ $# -gt 0 ]; do
  case "$1" in
    --repo|--name|--brief|--tier|--resume|--round|--timeout|--model|--log-dir)
      [ $# -ge 2 ] || { echo "missing value for $1" >&2; exit 1; } ;;
  esac
  case "$1" in
    --repo) repo="$2"; shift 2 ;;
    --name) name="$2"; shift 2 ;;
    --brief) brief="$2"; shift 2 ;;
    --tier) tier="$2"; shift 2 ;;
    --resume) resume="$2"; shift 2 ;;
    --round) round="$2"; shift 2 ;;
    --timeout) tmo="$2"; shift 2 ;;
    --edits-only) mode=(--mode accept-edits); shift ;;
    --read-only) ro=1; mode=(--mode accept-edits); shift ;;
    --model) model="$2"; shift 2 ;;
    --log-dir) logdir="$2"; shift 2 ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done

[ -n "$repo" ] && [ -n "$name" ] && [ -n "$brief" ] && { [ -n "$tier" ] || [ -n "$model" ]; } || {
  echo "usage: delegate.sh --repo DIR --name NAME --brief FILE --tier scout|trivial|simple|moderate|complex|hard [--model ID] [--resume ID] [--round N] [--read-only]" >&2; exit 1; }
case "$tier" in ""|scout|trivial|simple|moderate|complex|hard) ;; *) echo "bad tier: $tier" >&2; exit 1 ;; esac
case "$round" in ''|*[!0-9]*) echo "round must be a number" >&2; exit 1 ;; esac
[ -d "$repo" ] || { echo "repo not found: $repo" >&2; exit 1; }
[ -f "$brief" ] || { echo "brief not found: $brief" >&2; exit 1; }
case "$name" in *[!A-Za-z0-9._-]*) echo "name must be [A-Za-z0-9._-]" >&2; exit 1 ;; esac
# absolute paths: agy runs from inside the repo, so relative --add-dir/--brief would resolve wrongly
repo="$(cd "$repo" && pwd)"
brief="$(cd "$(dirname "$brief")" && pwd)/$(basename "$brief")"

PY=""
for p in python3 python; do "$p" -c "" 2>/dev/null && { PY="$p"; break; }; done
[ -n "$PY" ] || { echo "python is required to parse agy output" >&2; exit 1; }

picked=""
pick() { model="$(AGY="$AGY" bash "$HERE/pick-model.sh" --tier "$tier")" || { echo "AGY_FAILED no model"; exit 2; }; picked=1; }
[ -z "$model" ] && pick
echo "model=$model"

logdir="${logdir:-$repo/.agy}"
mkdir -p "$logdir"
logdir="$(cd "$logdir" && pwd)"
out="$logdir/run-$name-$round.json"
err="$logdir/run-$name-$round.err"

# Snapshot before the run: HEAD (worker commits must not hide changes), tree state (read-only check),
# and Claude's control files, which live in gitignored .agy/ and so never show in the diff.
is_git=""; git -C "$repo" rev-parse --git-dir >/dev/null 2>&1 && is_git=1
base=""; [ -n "$is_git" ] && base="$(git -C "$repo" rev-parse HEAD 2>/dev/null)"
[ -n "$base" ] && echo "base=$base"
tree_state() { [ -n "$is_git" ] && { git -C "$repo" status --porcelain --untracked-files=all -- . ':!.agy'; git -C "$repo" diff -- . ':!.agy'; } 2>/dev/null | cksum; }
control_state() {
  for d in "$repo/.agy" "$logdir"; do ls "$d"/verify*.cmd "$d"/setup.cmd 2>/dev/null; done | sort -u |
    while IFS= read -r f; do printf '%s ' "$f"; cksum < "$f"; done
}
tree0="$(tree_state)"; ctl0="$(control_state)"

run_agy() {
  # shortcut: brief goes in argv, Windows caps a command line at ~32k chars; switch to --input-format stream-json if briefs grow that big
  args=(-p "$(cat "$brief")" --model "$model" --output-format json
        --json-schema "$SCHEMA" --print-timeout "$tmo" --add-dir "$repo" "${mode[@]}")
  [ -n "$resume" ] && args=(-r "$resume" "${args[@]}")
  (cd "$repo" && "$AGY" "${args[@]}") > "$out" 2> "$err"
  rc=$?
}
run_agy

# The plan dropped a model since `agy models` was cached (e.g. a retired family):
# clear the cache, re-pick and retry once. Only for auto-picked models; agy fails this before any work.
if [ $rc -ne 0 ] && [ -n "$picked" ] && grep -q "not recognized as a known model" "$err" 2>/dev/null; then
  echo "note: $model is no longer on this plan, refreshing the model list" >&2
  rm -f "${AGY_DELEGATE_CACHE:-$HOME/.cache/agy-delegate}/models.txt"
  pick
  echo "model=$model"
  run_agy
fi

guard=0
if [ "$ctl0" != "$(control_state)" ]; then
  echo "CONTROL_FILES_CHANGED: the worker edited .agy/verify*.cmd or setup.cmd; restore them before verifying"; guard=6
fi
if [ -n "$base" ]; then
  head="$(git -C "$repo" rev-parse HEAD 2>/dev/null)"
  [ "$head" != "$base" ] && echo "HEAD_MOVED: worker created commits $base..$head; review with git diff $base"
fi
if [ -n "$ro" ] && [ -n "$is_git" ] && { [ "$tree0" != "$(tree_state)" ] || [ "${head:-$base}" != "$base" ]; }; then
  echo "READ_ONLY_VIOLATION: the run changed files:"; git -C "$repo" status --porcelain -- . ':!.agy' | head -20 | sed 's/^/    /'
  [ $guard -eq 0 ] && guard=7
fi

# Windows consoles default to cp1252; reports often contain non-ASCII (e.g. Vietnamese)
PYTHONIOENCODING=utf-8 "$PY" - "$out" "$rc" "$err" "$SCHEMA" "$guard" <<'EOF'
import json, sys
out, rc, err, schema_path, guard = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4], int(sys.argv[5])
def tail(path):
    try: return open(path, encoding="utf-8", errors="replace").read()[-1500:]
    except OSError: return ""
try:
    d = json.load(open(out, encoding="utf-8"))
    if not isinstance(d, dict): raise ValueError("not an object")
except Exception:
    print(f"AGY_FAILED exit={rc} output_not_json\n{tail(err)}")
    sys.exit(2)
s = d.get("structured_output")
u = d.get("usage") or {}
secs = d.get("duration_seconds") or 0
print(f"conversation_id={d.get('conversation_id') or ''}")
print(f"agy_status={d.get('status') or ''} turns={d.get('num_turns') or ''} seconds={round(secs) if isinstance(secs, (int, float)) else ''} tokens={u.get('total_tokens', '') if isinstance(u, dict) else ''}")
if rc != 0 or d.get("status") != "SUCCESS":
    print(f"AGY_FAILED exit={rc}")
    print(str(d.get("response") or "")[-1500:] or tail(err))
    sys.exit(2)

# minimal validation against report.schema.json: required keys, types, enums
schema = json.load(open(schema_path, encoding="utf-8"))
T = {"string": str, "array": list, "object": dict}
def problems(v, sc, path="report"):
    t = sc.get("type")
    if t and not isinstance(v, T[t]): return [f"{path} is not {t}"]
    if "enum" in sc and v not in sc["enum"]: return [f"{path}={v!r} not in {sc['enum']}"]
    p = []
    if t == "object":
        p += [f"{path}.{k} missing" for k in sc.get("required", []) if k not in v]
        for k, sub in sc.get("properties", {}).items():
            if k in v: p += problems(v[k], sub, f"{path}.{k}")
    if t == "array" and "items" in sc:
        for i, x in enumerate(v): p += problems(x, sc["items"], f"{path}[{i}]")
    return p
bad = problems(s, schema) if s is not None else ["structured_output missing"]
if bad:
    print("NO_STRUCTURED_REPORT " + "; ".join(bad[:5]))
    print(str(d.get("response") or "")[-1500:])
    sys.exit(3)
print("report=" + json.dumps(s, ensure_ascii=False))
sys.exit(guard)
EOF
