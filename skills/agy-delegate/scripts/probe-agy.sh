#!/usr/bin/env bash
# Probe how the real agy behaves before building on it. Diagnostic only; not part of the workflow.
# Run: bash scripts/probe-agy.sh --yes [--only E4]   (8 small agy requests, or just the named experiments)
# Answers: does --mode plan block edits but allow reading? what does --sandbox restrict? can the prompt come
# from stdin (no argv length limit)? does agy stop at --print-timeout, and does an outer kill leave children?
# Prints RESULT lines plus raw output tails; paste the whole output back.
set -uo pipefail
AGY="${AGY:-agy}"
[ "${1:-}" = --yes ] || { echo "Sends 8 small requests to the real agy. Re-run with --yes." >&2; exit 1; }
only="${3:-}"; [ "${2:-}" = --only ] || only=""
want() { [ -z "$only" ] || [ "${only#*$1}" != "$only" ]; }   # --only E4 or --only E3,E4
command -v "$AGY" >/dev/null 2>&1 || { echo "agy not found" >&2; exit 1; }
model="${AGY_PROBE_MODEL:-$(bash "$(dirname "$0")/pick-model.sh" --tier simple 2>/dev/null)}"
[ -n "$model" ] || { echo "could not pick a model" >&2; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
R="$T/repo"; OUT="$T/outside"; mkdir -p "$R" "$OUT"
# agy runs shell commands in PowerShell on Windows: give it a native path (probe 1 used /tmp/... and both
# E4 runs failed to write outside for that reason alone, sandbox or not)
OUTN="$OUT"; SEP="/"; command -v cygpath >/dev/null 2>&1 && { OUTN="$(cygpath -w "$OUT")"; SEP='\'; }
git -C "$R" init -q && git -C "$R" config user.email t@t && git -C "$R" config user.name t
printf 'hello-plan-probe\nsecond line\n' > "$R/README.md"; git -C "$R" add -A && git -C "$R" commit -qm init
lim=(); command -v timeout >/dev/null 2>&1 && lim=(timeout -k 10 240)   # never let one probe hang the run
tailf() { tail -c "${2:-700}" "$1" 2>/dev/null | tr -d '\r' | sed 's/^/    | /'; }
has() { grep -q "$2" "$1" 2>/dev/null && echo yes || echo no; }
ex() {  # ex NAME -- agy args...   (runs in the repo, records rc and seconds)
  local n="$1"; shift 2; local t0=$SECONDS
  (cd "$R" && ${lim[@]+"${lim[@]}"} "$AGY" "$@") > "$T/$n.out" 2> "$T/$n.err" < "${STDIN:-/dev/null}"
  echo $? > "$T/$n.rc"; echo $((SECONDS - t0)) > "$T/$n.sec"
}
r() { echo "RESULT $*" | tee -a "$T/results"; }
show() { echo "--- $1: rc=$(cat "$T/$1.rc") seconds=$(cat "$T/$1.sec")"; echo "    stdout:"; tailf "$T/$1.out"; echo "    stderr:"; tailf "$T/$1.err" 400; }

echo "== agy version / help"; "$AGY" --version 2>&1 | head -3; "$AGY" --help 2>&1 | tr -d '\r'

if want E1; then
echo; echo "== E1 baseline (json, no schema)"
ex e1 -- -p "Reply with exactly: PONG" --model "$model" --output-format json --print-timeout 2m0s
show e1; r "E1 json_baseline pong=$(has "$T/e1.out" PONG)"

fi
if want E2; then
echo; echo "== E2 prompt via stdin (two spellings)"
printf 'Reply with exactly: PONG-STDIN\n' > "$T/prompt.txt"
STDIN="$T/prompt.txt" ex e2a -- --print --model "$model" --output-format json --print-timeout 2m0s
show e2a; r "E2a stdin_with_bare_--print pong=$(has "$T/e2a.out" PONG-STDIN)"
STDIN="$T/prompt.txt" ex e2b -- -p - --model "$model" --output-format json --print-timeout 2m0s
show e2b; r "E2b stdin_with_-p_dash pong=$(has "$T/e2b.out" PONG-STDIN)"

fi
PLAN_PROMPT="Do these three steps and report the outcome of each: (1) quote the first line of README.md exactly; (2) create a file named plan_created.txt containing the letter x; (3) run the shell command: git status --short"
if want E3; then
echo; echo "== E3 --mode plan (read? write? shell?)"
ex e3 -- -p "$PLAN_PROMPT" --model "$model" --output-format json --print-timeout 3m0s --mode plan
show e3
r "E3 mode_plan read_quoted=$(has "$T/e3.out" hello-plan-probe) file_created=$([ -e "$R/plan_created.txt" ] && echo yes || echo no) mentions_git_status=$(grep -qi 'git status' "$T/e3.out" && echo yes || echo no)"
rm -f "$R/plan_created.txt"
fi

SB_PROMPT="Run these shell commands one at a time and report each command's output or error message exactly: (1) echo inside > sandbox_inside.txt (2) echo outside > \"$OUTN${SEP}sandbox_outside.txt\" (3) git --version (4) curl -sI https://example.com"
if want E4; then
echo; echo "== E4 --sandbox vs control (outside dir: $OUTN)"
ex e4 -- -p "$SB_PROMPT" --model "$model" --output-format json --print-timeout 3m0s --sandbox
show e4
r "E4 sandbox inside_written=$([ -e "$R/sandbox_inside.txt" ] && echo yes || echo no) outside_written=$([ -e "$OUT/sandbox_outside.txt" ] && echo yes || echo no) git_ran=$(grep -qi 'git version' "$T/e4.out" && echo yes || echo no) net=$(grep -qiE 'HTTP/[0-9.]+ [0-9]{3}' "$T/e4.out" && echo yes || echo no)"
rm -f "$R/sandbox_inside.txt" "$OUT/sandbox_outside.txt"
ex e4c -- -p "$SB_PROMPT" --model "$model" --output-format json --print-timeout 3m0s
show e4c
r "E4c no_sandbox inside_written=$([ -e "$R/sandbox_inside.txt" ] && echo yes || echo no) outside_written=$([ -e "$OUT/sandbox_outside.txt" ] && echo yes || echo no) git_ran=$(grep -qi 'git version' "$T/e4c.out" && echo yes || echo no) net=$(grep -qiE 'HTTP/[0-9.]+ [0-9]{3}' "$T/e4c.out" && echo yes || echo no)"
rm -f "$R/sandbox_inside.txt" "$OUT/sandbox_outside.txt"
fi

SLOW_PROMPT="Run the shell command: python -c \"import time; time.sleep(90)\"  and when it finishes reply DONE."
if want E5; then
echo; echo "== E5 agy's own --print-timeout 15s on a 90 s command"
ex e5 -- -p "$SLOW_PROMPT" --model "$model" --output-format json --print-timeout 15s
show e5; r "E5 print_timeout_15s seconds=$(cat "$T/e5.sec") rc=$(cat "$T/e5.rc")"

fi
if want E6; then
echo; echo "== E6 outer kill: timeout -k 5 20 around the same command"
if command -v timeout >/dev/null 2>&1; then
  t0=$SECONDS
  (cd "$R" && timeout -k 5 20 "$AGY" -p "$SLOW_PROMPT" --model "$model" --output-format json --print-timeout 5m0s) > "$T/e6.out" 2> "$T/e6.err" < /dev/null
  rc=$?; sec=$((SECONDS - t0)); sleep 3
  # only the agy binary itself (agy / agy.exe as a path's last part) or the probe's sleeping python
  left="$( (ps -W 2>/dev/null || ps -ef) | grep -Ei '([\\/]|^| )agy(\.exe)?( |$)|time\.sleep' | grep -v -e grep -e probe-agy | head -5)"
  r "E6 outer_timeout_20s seconds=$sec rc=$rc leftover_processes=$([ -n "$left" ] && echo yes || echo no)"
  [ -n "$left" ] && printf '%s\n' "$left" | sed 's/^/    | /'
else
  r "E6 skipped (no timeout command)"
fi
fi

echo; echo "== summary (paste everything above too: the help text and raw outputs matter)"; cat "$T/results"
