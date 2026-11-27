#!/usr/bin/env bash
# Run one agy round and print a compact, parseable summary.
# Usage: delegate.sh --repo DIR --name NAME --brief FILE --tier scout|trivial|simple|moderate|complex|hard
#                    [--model ID] [--resume CONVERSATION_ID] [--round N]
#                    [--timeout 30m] [--edits-only] [--log-dir DIR]
# Model: --model wins; else pick-model.sh picks the most fitting (model, effort) for --tier on this plan.
# Exit: 0 ok · 1 usage · 2 agy failed/timed out · 3 no valid structured report
set -uo pipefail

AGY="${AGY:-agy}"                      # override for tests
HERE="$(cd "$(dirname "$0")" && pwd)"
SCHEMA="$HERE/../schemas/report.schema.json"

repo="" name="" brief="" tier="" resume="" round=1 tmo="30m" mode=() model="" logdir=""
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) repo="$2"; shift 2 ;;
    --name) name="$2"; shift 2 ;;
    --brief) brief="$2"; shift 2 ;;
    --tier) tier="$2"; shift 2 ;;
    --resume) resume="$2"; shift 2 ;;
    --round) round="$2"; shift 2 ;;
    --timeout) tmo="$2"; shift 2 ;;
    --edits-only) mode=(--mode accept-edits); shift ;;
    --model) model="$2"; shift 2 ;;
    --log-dir) logdir="$2"; shift 2 ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done

[ -n "$repo" ] && [ -n "$name" ] && [ -n "$brief" ] && { [ -n "$tier" ] || [ -n "$model" ]; } || {
  echo "usage: delegate.sh --repo DIR --name NAME --brief FILE --tier scout|trivial|simple|moderate|complex|hard [--model ID] [--resume ID] [--round N]" >&2; exit 1; }
case "$tier" in ""|scout|trivial|simple|moderate|complex|hard) ;; *) echo "bad tier: $tier" >&2; exit 1 ;; esac
[ -d "$repo" ] || { echo "repo not found: $repo" >&2; exit 1; }
[ -f "$brief" ] || { echo "brief not found: $brief" >&2; exit 1; }
case "$name" in *[!A-Za-z0-9._-]*) echo "name must be [A-Za-z0-9._-]" >&2; exit 1 ;; esac

PY=""
for p in python3 python; do "$p" -c "" 2>/dev/null && { PY="$p"; break; }; done
[ -n "$PY" ] || { echo "python is required to parse agy output" >&2; exit 1; }

picked=""
pick() { model="$(AGY="$AGY" bash "$HERE/pick-model.sh" --tier "$tier")" || { echo "AGY_FAILED no model"; exit 2; }; picked=1; }
[ -z "$model" ] && pick
echo "model=$model"

logdir="${logdir:-$repo/.agy}"
mkdir -p "$logdir"
out="$logdir/run-$name-$round.json"
err="$logdir/run-$name-$round.err"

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

# Windows consoles default to cp1252; reports often contain non-ASCII (e.g. Vietnamese)
PYTHONIOENCODING=utf-8 "$PY" - "$out" "$rc" "$err" <<'EOF'
import json, sys
out, rc, err = sys.argv[1], int(sys.argv[2]), sys.argv[3]
try:
    d = json.load(open(out, encoding="utf-8"))
except Exception:
    tail = open(err, encoding="utf-8", errors="replace").read()[-1500:]
    print(f"AGY_FAILED exit={rc} output_not_json\n{tail}")
    sys.exit(2)
s = d.get("structured_output")
u = d.get("usage", {})
print(f"conversation_id={d.get('conversation_id','')}")
print(f"agy_status={d.get('status','')} turns={d.get('num_turns','')} seconds={round(d.get('duration_seconds',0))} tokens={u.get('total_tokens','')}")
if rc != 0 or d.get("status") != "SUCCESS":
    print(f"AGY_FAILED exit={rc}")
    print((d.get("response") or "")[-1500:])
    sys.exit(2)
if not isinstance(s, dict) or "status" not in s:
    print("NO_STRUCTURED_REPORT")
    print((d.get("response") or "")[-1500:])
    sys.exit(3)
print("report=" + json.dumps(s, ensure_ascii=False))
EOF
