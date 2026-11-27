#!/usr/bin/env bash
# Self-check for delegate.sh and verify.sh with a stub agy. Run: bash scripts/selftest.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1 (want $2, got $3)"; fails=$((fails+1)); fi; }

# stub agy: behavior picked by STUB env var
cat > "$T/agy" <<'EOF'
#!/usr/bin/env bash
case "$STUB" in
  ok)   echo '{"conversation_id":"c1","status":"SUCCESS","response":"r","num_turns":1,"duration_seconds":2,"usage":{"total_tokens":9},"structured_output":{"status":"done","files_changed":["a.py"],"commands_run":[],"out_of_scope_edits":[],"unsure":[],"summary":"Đà Nẵng đ"}}' ;;
  nostruct) echo '{"conversation_id":"c1","status":"SUCCESS","response":"plain text"}' ;;
  crash) echo "boom" >&2; exit 7 ;;
esac
EOF
chmod +x "$T/agy"
mkdir -p "$T/repo"; echo "do it" > "$T/brief.md"
run() { STUB="$1" AGY="$T/agy" bash "$HERE/delegate.sh" --repo "$T/repo" --name t --brief "$T/brief.md" --effort low > "$T/out.txt" 2>&1; echo $?; }

check "delegate ok exits 0"            0 "$(run ok)"
check "delegate prints conversation id" 1 "$(grep -c '^conversation_id=c1$' "$T/out.txt")"
check "delegate prints report"          1 "$(grep -c '^report={"status": "done"' "$T/out.txt")"
check "delegate no structured -> 3"     3 "$(run nostruct)"
check "delegate agy crash -> 2"         2 "$(run crash)"
check "delegate bad effort -> 1"        1 "$(AGY="$T/agy" bash "$HERE/delegate.sh" --repo "$T/repo" --name t --brief "$T/brief.md" --effort huge >/dev/null 2>&1; echo $?)"
check "delegate bad name -> 1"          1 "$(AGY="$T/agy" bash "$HERE/delegate.sh" --repo "$T/repo" --name 'a b' --brief "$T/brief.md" --effort low >/dev/null 2>&1; echo $?)"

# verify.sh
mkdir -p "$T/node" "$T/py/tests" "$T/empty" "$T/custom/.agy"
echo '{"scripts":{"test":"x","lint":"y"}}' > "$T/node/package.json"; touch "$T/node/pnpm-lock.yaml"
check "verify detects pnpm lint+test"   "WOULD_RUN pnpm run lint|WOULD_RUN pnpm run test" "$(bash "$HERE/verify.sh" "$T/node" --dry-run | paste -sd'|')"
touch "$T/py/pyproject.toml" "$T/py/tests/test_a.py"
check "verify detects pytest"           "WOULD_RUN python -m pytest -q" "$(bash "$HERE/verify.sh" "$T/py" --dry-run)"
check "verify nothing -> 4"             4 "$(bash "$HERE/verify.sh" "$T/empty" >/dev/null; echo $?)"
printf 'true\r\n# comment\n' > "$T/custom/.agy/verify.cmd"
check "verify.cmd pass -> 0"            0 "$(bash "$HERE/verify.sh" "$T/custom" >/dev/null; echo $?)"
printf 'true\nfalse\n' > "$T/custom/.agy/verify.cmd"
check "verify.cmd fail -> 1"            1 "$(bash "$HERE/verify.sh" "$T/custom" >/dev/null; echo $?)"

[ $fails -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
