#!/usr/bin/env bash
# Check the skill against the REAL agy on this machine (signed in). Spends a few small requests.
# Run: bash scripts/livetest.sh --yes [--tier trivial]
# It checks what selftest.sh can only assume with a stub: the `agy models` format, the JSON output
# fields delegate.sh parses, --json-schema structured output, --resume, --mode accept-edits, and the
# wording agy uses when a model is unknown (the retired-model retry depends on it).
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
AGY="${AGY:-agy}"
yes="" tier="trivial"
while [ $# -gt 0 ]; do
  case "$1" in
    --yes) yes=1; shift ;;
    --tier) tier="${2:?}"; shift 2 ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done
[ -n "$yes" ] || { echo "This sends ~7 short requests to agy (uses your quota). Re-run with --yes." >&2; exit 1; }
command -v "$AGY" >/dev/null 2>&1 || { echo "agy not found on PATH" >&2; exit 1; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | head -15 | sed 's/^/    /'; fails=$((fails+1)); }
export AGY_DELEGATE_CACHE="$T/cache"

# 1. model listing: tab-separated ids that pick-model.sh can parse
"$AGY" models > "$T/models.txt" 2>&1
if grep -q $'\t' "$T/models.txt"; then pass "agy models is tab-separated"; else fail "agy models is tab-separated" "$(head -5 "$T/models.txt")"; fi
if model="$(bash "$HERE/pick-model.sh" --tier "$tier" 2>"$T/pick.err")"; then
  pass "pick-model --tier $tier -> $model"
else
  fail "pick-model --tier $tier" "$(cat "$T/pick.err"; head -5 "$T/models.txt")"
fi
bash "$HERE/pick-model.sh" --list 2>/dev/null | sed 's/^/    /'

# 2. a tiny build round in a scratch repo
R="$T/repo"; mkdir -p "$R" && git -C "$R" init -q && git -C "$R" config user.email t@t && git -C "$R" config user.name t
echo "# scratch" > "$R/README.md"; echo ".agy/" > "$R/.gitignore"; git -C "$R" add -A && git -C "$R" commit -qm init
cat > "$T/b1.md" <<'EOF'
Create a file named hello.txt in the current directory containing exactly one line: hi
Do not edit any other file. Do not commit. Then fill the JSON report.
EOF
bash "$HERE/delegate.sh" --repo "$R" --name live --brief "$T/b1.md" --tier "$tier" > "$T/r1.txt" 2>&1; rc=$?
cid="$(sed -n 's/^conversation_id=//p' "$T/r1.txt")"
[ $rc -eq 0 ] && pass "delegate round 1 exit 0" || fail "delegate round 1 exit 0 (got $rc)" "$(tail -15 "$T/r1.txt")"
[ -n "$cid" ] && pass "conversation_id is present" || fail "conversation_id is present" "$(head -c 600 "$R/.agy/run-live-1.json")"
grep -q '^agy_status=SUCCESS turns=[0-9]' "$T/r1.txt" && grep -Eq 'tokens=[0-9]+' "$T/r1.txt" &&
  pass "status/turns/tokens fields parsed" || fail "status/turns/tokens fields parsed" "$(grep '^agy_status' "$T/r1.txt")"
grep -q '^report={' "$T/r1.txt" && pass "--json-schema gives structured_output" || fail "--json-schema gives structured_output" "$(head -c 600 "$R/.agy/run-live-1.json")"
[ "$(cat "$R/hello.txt" 2>/dev/null)" = "hi" ] && pass "worker made the edit" || fail "worker made the edit" "$(ls -la "$R")"

# 3. resume the same conversation
if [ -n "$cid" ]; then
  printf 'Append a second line to hello.txt: there\nDo not commit. Fill the JSON report again.\n' > "$T/b2.md"
  bash "$HERE/delegate.sh" --repo "$R" --name live --round 2 --resume "$cid" --brief "$T/b2.md" --tier "$tier" > "$T/r2.txt" 2>&1; rc=$?
  [ $rc -eq 0 ] && [ "$(tail -1 "$R/hello.txt" 2>/dev/null)" = "there" ] && pass "--resume round works" ||
    fail "--resume round works (exit $rc)" "$(tail -10 "$T/r2.txt")"
fi

# 4. read-only scout with --mode accept-edits
printf 'List the files in this directory and summarize them. Do not edit, create or delete any file. Fill the JSON report.\n' > "$T/b3.md"
bash "$HERE/delegate.sh" --repo "$R" --name scout --tier scout --read-only --brief "$T/b3.md" > "$T/r3.txt" 2>&1; rc=$?
case $rc in
  0) pass "--read-only scout run" ;;
  7) pass "--read-only caught an edit by the scout (the guard works; the model ignored the brief)" ;;
  *) fail "--read-only scout run (exit $rc)" "$(tail -10 "$T/r3.txt")" ;;
esac

# 5b. ask.sh: answer schema over an outside file
mkdir -p "$T/docs"; printf 'The deploy window is Tuesday 14:00 UTC.\n' > "$T/docs/ops.md"
bash "$HERE/ask.sh" --repo "$R" --name liveask --question "When is the deploy window? Cite the file." --include "$T/docs" > "$T/ask.txt" 2>&1; rc=$?
[ $rc -eq 0 ] && grep -qi 'tuesday' "$T/ask.txt" && pass "ask.sh answers with the answer schema" || fail "ask.sh answers with the answer schema (exit $rc)" "$(tail -15 "$T/ask.txt")"

# 5c. review.sh: review schema on an uncommitted change
printf 'import os\ndef run(cmd):\n    os.system("sh -c " + cmd)\n' > "$R/runner.py"
bash "$HERE/review.sh" --repo "$R" --name liverev --focus security > "$T/rev.txt" 2>&1; rc=$?
[ $rc -eq 0 ] && grep -q '^verdict=' "$T/rev.txt" && pass "review.sh returns findings with the review schema" || fail "review.sh returns findings with the review schema (exit $rc)" "$(tail -15 "$T/rev.txt")"
rm -f "$R/runner.py"

# 5d. sandbox: does the real agy work with only its checkout writable? (skipped where no backend exists)
sbk="$(AGY_SANDBOX=auto bash "$HERE/sandbox.sh" --probe 2>/dev/null)"
if [ "$sbk" = off ]; then
  echo "SKIP sandbox: no bwrap / sandbox-exec on this OS"
else
  printf 'Create a file named sandboxed.txt containing exactly: ok\nDo not edit any other file. Fill the JSON report.\n' > "$T/b4.md"
  AGY_SANDBOX=auto bash "$HERE/delegate.sh" --repo "$R" --name livesb --brief "$T/b4.md" --tier "$tier" > "$T/r4.txt" 2>&1; rc=$?
  if [ $rc -eq 0 ] && [ "$(cat "$R/sandboxed.txt" 2>/dev/null)" = ok ]; then
    pass "agy works inside the $sbk sandbox (you can set AGY_SANDBOX=auto)"
  else
    fail "agy inside the $sbk sandbox (exit $rc); agy may need another writable dir: add it to AGY_SANDBOX_RW" \
      "$(tail -8 "$T/r4.txt"; tail -8 "$R/.agy/run-livesb-1.err" 2>/dev/null)"
  fi
fi

# 5. wording of agy's unknown-model error vs the pattern delegate.sh uses for the retired-model retry
re="${AGY_MODEL_ERROR_RE:-$(sed -n 's/.*AGY_MODEL_ERROR_RE:-\(.*\)}"$/\1/p' "$HERE/delegate.sh")}"
(cd "$R" && "$AGY" -p "say ok" --model gemini-0-nonexistent-low --output-format json) > "$T/bad.out" 2> "$T/bad.err"
if grep -Eiq "$re" "$T/bad.err" "$T/bad.out"; then
  pass "unknown-model error matches the retry pattern"
else
  fail "unknown-model error matches the retry pattern; set AGY_MODEL_ERROR_RE to match this text:" "$(cat "$T/bad.err" "$T/bad.out" | head -c 800)"
fi

echo
[ $fails -eq 0 ] && echo "LIVE: ALL PASS" || { echo "LIVE: $fails FAILED"; exit 1; }
