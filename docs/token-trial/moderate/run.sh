#!/usr/bin/env bash
# One Gemini-only run on a harder moderate task.  usage: RUNS=dir run.sh <m1|m2|r1> <model> <n>
# m1 cron next_run, m2 refund ledger (hidden tests against ref/), r1 review.sh on 9 planted bugs.
# SKILL_SCRIPTS: scripts dir for r1 (default: this checkout's).
S="$(cd "$(dirname "$0")" && pwd)"; t=$1; m=$2; id="${t}_${m}_$3"; R="${RUNS:?}/$id"
bash "$S/../v2/make_repo.sh" s1 "$R" || exit 1
cd "$R" || exit 1
if [ "$t" = r1 ]; then
  cp "$S/review_me.py" shop/sync.py
  bash "${SKILL_SCRIPTS:-$S/../../../skills/agy-delegate/scripts}/review.sh" --repo "$R" --name r1 --model "$m" > "$RUNS/$id.txt" 2>&1
  cp .agy/run-r1-1.json "$RUNS/$id.json"
else
  agy -p "$(cat "$S/prompts/$t.txt")

Work autonomously: do not ask questions, do not commit. End with a short summary." --model "$m" --output-format json --print-timeout 20m --add-dir "$R" > "$RUNS/$id.json" 2> "$RUNS/$id.err" < /dev/null
fi
