#!/usr/bin/env bash
# usage: run.sh <scenario> <arm> <basedir>
S="$(cd "$(dirname "$0")" && pwd)"; sc=$1; arm=$2; base=$3
R="$S/runs/${sc}_${arm}"; rm -rf "$R"; mkdir -p "$S/runs"; cp -r "$S/$base" "$R"
cd "$R" || exit 1
start=$(date +%s)
claude -p "$(cat "$S/prompts/${sc}_${arm}.txt")" --output-format json --no-session-persistence \
  --allowedTools "Bash" "Read" "Edit" "Write" "Glob" "Grep" "Skill" --max-budget-usd 8 \
  > "$S/runs/${sc}_${arm}.json" 2> "$S/runs/${sc}_${arm}.err"
echo "$sc $arm rc=$? secs=$(( $(date +%s) - start ))" >> "$S/runs/done.txt"
