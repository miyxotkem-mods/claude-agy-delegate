#!/usr/bin/env bash
# One trial run.  usage: run.sh <scenario s1..s8> <arm A|B|C> [gemini-model-for-C]
#   A = Claude alone · B = Claude + agy-delegate skill (prompt names the skill and its scripts)
#   N = like B, but phrased the way a user would: "Giao cho Gemini làm việc này." only · C = Gemini alone
# RUNS (default ./runs) holds runs/<id>/ (the repo after the run) and runs/<id>.json (CLI output).
# CLAUDE_MODEL / CLAUDE_EFFORT pin the Claude side (defaults claude-opus-5-5 / high).
# PLUGIN_DIR=<checkout> tests that checkout of the plugin instead of the installed one.
S="$(cd "$(dirname "$0")" && pwd)"; sc=$1; arm=$2; gm=${3:-}
RUNS="${RUNS:-$S/runs}"; id="${sc}_${arm}${gm:+_$gm}"; R="$RUNS/$id"
rm -rf "$R"; mkdir -p "$RUNS"; bash "$S/make_repo.sh" "$sc" "$R" || exit 1
FOOT="Work autonomously: do not ask questions, do not commit. End with a short summary of what you did."
FG="Run its scripts in the FOREGROUND (never run_in_background), with Bash timeout 600000."
case "$sc" in
  s3) PRE="Nhờ Gemini đọc code và trả lời câu hỏi (ask.sh). Use the agy-delegate skill (Gemini/agy). $FG" ;;
  s4) PRE="Nhờ Gemini review thay đổi này (review.sh). Use the agy-delegate skill (Gemini/agy). $FG" ;;
  *)  PRE="Giao cho Gemini làm task này. Use the agy-delegate skill (Gemini/agy). $FG" ;;
esac
core="$(cat "$S/prompts/$sc.txt")"
cd "$R" || exit 1
start=$(date +%s)
case "$arm" in
  A) prompt="$core

$FOOT" ;;
  N) prompt="Giao cho Gemini làm việc này.

$core

$FOOT" ;;
  B) prompt="$PRE

$core

$FOOT" ;;
esac
plug=()
[ -n "${PLUGIN_DIR:-}" ] && plug=(--plugin-dir "$PLUGIN_DIR" --settings '{"enabledPlugins":{"agy-delegate@agy-delegate":false}}')
if [ "$arm" = C ]; then
  agy -p "$core

$FOOT" --model "$gm" --output-format json --print-timeout 30m > "$RUNS/$id.json" 2> "$RUNS/$id.err"
else
  claude -p "$prompt" --model "${CLAUDE_MODEL:-claude-opus-5-5}" --effort "${CLAUDE_EFFORT:-high}" \
    --output-format json --no-session-persistence \
    --allowedTools "Bash" "Read" "Edit" "Write" "Glob" "Grep" "Skill" --max-budget-usd 8 \
    > "$RUNS/$id.json" 2> "$RUNS/$id.err"
fi
echo "$id rc=$? secs=$(( $(date +%s) - start ))" >> "$RUNS/done.txt"
