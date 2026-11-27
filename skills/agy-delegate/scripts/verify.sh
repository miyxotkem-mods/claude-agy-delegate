#!/usr/bin/env bash
# Detect and run the project's checks; Claude's independent verdict, not Gemini's.
# Usage: verify.sh REPO [--dry-run]
# Commands come from REPO/.agy/verify.cmd (one per line) if present, else auto-detected.
# Exit: 0 all pass · 1 something failed · 4 nothing to run
set -uo pipefail

repo="${1:?usage: verify.sh REPO [--dry-run]}"
dry="${2:-}"
cd "$repo" || exit 1

cmds=()
has_script() { grep -Eq "\"$1\"[[:space:]]*:" package.json 2>/dev/null; }

if [ -f .agy/verify.cmd ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    [ -n "$line" ] && [ "${line#\#}" = "$line" ] && cmds+=("$line")
  done < .agy/verify.cmd
else
  if [ -f package.json ]; then
    pm=npm
    [ -f pnpm-lock.yaml ] && pm=pnpm
    [ -f yarn.lock ] && pm=yarn
    [ -f bun.lockb ] || [ -f bun.lock ] && pm=bun
    # shortcut: grep matches the key anywhere in package.json, fine unless a dependency is literally named "test"/"lint"/...
    for s in typecheck lint test build; do has_script "$s" && cmds+=("$pm run $s"); done
  fi
  if [ -f pyproject.toml ] || [ -f pytest.ini ] || [ -f setup.cfg ] || [ -d tests ]; then
    grep -qs "ruff" pyproject.toml && cmds+=("ruff check .")
    [ -n "$(find . -path ./node_modules -prune -o \( -name 'test_*.py' -o -name '*_test.py' \) -print -quit 2>/dev/null)" ] && cmds+=("python -m pytest -q")
  fi
  [ -f Cargo.toml ] && cmds+=("cargo test")
  [ -f go.mod ] && cmds+=("go vet ./..." "go test ./...")
  if [ ${#cmds[@]} -eq 0 ] && [ -f Makefile ] && grep -Eq '^test:' Makefile; then cmds+=("make test"); fi
fi

if [ ${#cmds[@]} -eq 0 ]; then
  echo "NOTHING_TO_RUN: add commands to $repo/.agy/verify.cmd"
  exit 4
fi

fail=0
for c in "${cmds[@]}"; do
  if [ "$dry" = "--dry-run" ]; then echo "WOULD_RUN $c"; continue; fi
  log="$(bash -c "$c" 2>&1)"; rc=$?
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
