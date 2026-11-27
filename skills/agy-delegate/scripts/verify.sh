#!/usr/bin/env bash
# Detect and run the project's checks; Claude's independent verdict, not Gemini's.
# Usage: verify.sh REPO [--dry-run] [--phase NAME]
# Commands come from .agy/verify-NAME.cmd (with --phase), else .agy/verify.cmd (one per line), else auto-detected.
# In a phase worktree these files are read from the main checkout (.agy/ is gitignored).
# Each command runs with CI=1 (no watch mode / prompts) and a time limit: AGY_VERIFY_TIMEOUT (default 20m).
# Exit: 0 all pass · 1 something failed · 4 nothing to run
set -uo pipefail

repo="${1:?usage: verify.sh REPO [--dry-run] [--phase NAME]}"; shift
dry="" phase=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) dry="--dry-run"; shift ;;
    --phase) phase="$2"; shift 2 ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done
cd "$repo" || { echo "repo not found: $repo" >&2; exit 1; }

PY=""
for p in python3 python; do "$p" -c "" 2>/dev/null && { PY="$p"; break; }; done
cmds=()
has_script() {
  if [ -n "$PY" ]; then
    "$PY" -c 'import json,sys; sys.exit(0 if sys.argv[1] in (json.load(open("package.json")).get("scripts") or {}) else 1)' "$1" 2>/dev/null
  else  # no python: rough match anywhere in package.json
    grep -Eq "\"$1\"[[:space:]]*:" package.json 2>/dev/null
  fi
}

# .agy/ is gitignored, so a phase worktree has none: fall back to the main checkout's verify.cmd
main=""
common="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" && main="$(dirname "$common")"
vcmd=""
names=(verify.cmd); [ -n "$phase" ] && names=("verify-$phase.cmd" verify.cmd)
for n in "${names[@]}"; do
  for d in .agy "$main/.agy"; do
    [ -f "$d/$n" ] && { vcmd="$d/$n"; break 2; }
  done
done
[ -n "$phase" ] && [ "$vcmd" = "${vcmd%verify-$phase.cmd}" ] && echo "note: no verify-$phase.cmd, running the full checks" >&2

if [ -n "$vcmd" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    [ -n "$line" ] && [ "${line#\#}" = "$line" ] && cmds+=("$line")
  done < "$vcmd"
else
  if [ -f package.json ]; then
    pm=npm
    [ -f pnpm-lock.yaml ] && pm=pnpm
    [ -f yarn.lock ] && pm=yarn
    [ -f bun.lockb ] || [ -f bun.lock ] && pm=bun
    for s in typecheck lint test build; do has_script "$s" && cmds+=("$pm run $s"); done
  fi
  if [ -f pyproject.toml ] || [ -f pytest.ini ] || [ -f setup.cfg ] || [ -d tests ]; then
    grep -qs "ruff" pyproject.toml && cmds+=("ruff check .")
    [ -n "$(find . \( -name node_modules -o -name .venv -o -name venv -o -name .git \) -prune -o \( -name 'test_*.py' -o -name '*_test.py' \) -print -quit 2>/dev/null)" ] && cmds+=("${PY:-python} -m pytest -q")
  fi
  [ -f Cargo.toml ] && cmds+=("cargo test")
  [ -f go.mod ] && cmds+=("go vet ./..." "go test ./...")
  if [ ${#cmds[@]} -eq 0 ] && [ -f Makefile ] && grep -Eq '^test:' Makefile; then cmds+=("make test"); fi
fi

if [ ${#cmds[@]} -eq 0 ]; then
  echo "NOTHING_TO_RUN: add commands to $repo/.agy/verify.cmd"
  exit 4
fi

tmo="${AGY_VERIFY_TIMEOUT:-20m}"
# time limit: GNU timeout, gtimeout (Homebrew coreutils on macOS), else the bundled python runner
HERE="$(cd "$(dirname "$0")" && pwd)"
timer="${AGY_VERIFY_TIMER:-auto}"
lim=()
case "$timer" in
  auto)
    if command -v timeout >/dev/null 2>&1; then lim=(timeout -k 10s "$tmo")
    elif command -v gtimeout >/dev/null 2>&1; then lim=(gtimeout -k 10s "$tmo")
    elif [ -n "$PY" ]; then lim=("$PY" "$HERE/timeout.py" "$tmo")
    else echo "note: no timeout tool or python; checks run without a time limit" >&2; fi ;;
  python) lim=("${PY:?python required}" "$HERE/timeout.py" "$tmo") ;;
  none) ;;
  *) lim=("$timer" -k 10s "$tmo") ;;
esac
fail=0
for c in "${cmds[@]}"; do
  if [ "$dry" = "--dry-run" ]; then echo "WOULD_RUN $c"; continue; fi
  log="$(CI=1 ${lim[@]+"${lim[@]}"} bash -c "$c" 2>&1 </dev/null)"; rc=$?
  [ $rc -eq 124 ] && [ ${#lim[@]} -gt 0 ] && log="$log
TIMEOUT after $tmo (watch mode or a hang?)"
  if [ $rc -eq 0 ]; then
    echo "PASS $c"
  else
    fail=1
    echo "FAIL($rc) $c"
    printf '%s\n' "$log" | tail -n 40 | sed 's/^/    /'
  fi
done
[ "$dry" = "--dry-run" ] && exit 0
exit $fail
