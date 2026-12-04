#!/usr/bin/env bash
# Detect and run the project's checks; Claude's independent verdict, not Gemini's.
# Usage: verify.sh REPO [--dry-run] [--phase NAME] [--save-baseline FILE | --baseline FILE] [--base REV]
# Commands come from .agy/verify-NAME.cmd (with --phase), else .agy/verify.cmd (one per line), else auto-detected.
# In a phase worktree these files are read from the main checkout (.agy/ is gitignored).
# Each command runs with CI=1 (no watch mode / prompts) and a time limit: AGY_VERIFY_TIMEOUT (default 20m).
# --save-baseline FILE records PASS/FAIL per command (run it on the base commit, before workers start).
# --baseline FILE: a command that also failed in FILE is reported KNOWN_FAIL and does not fail the run;
#   one that passed there and fails now is a FAIL. Granularity is per command, not per test case.
# In a git repo it also scans the change for secrets (secrets.py on `git diff --base` (default HEAD) plus
#   untracked files; gitleaks too if installed). A finding is a FAIL. AGY_SECRET_SCAN=0 turns it off.
# Exit: 0 all pass · 1 something failed · 4 nothing to run
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"

repo="${1:?usage: verify.sh REPO [--dry-run] [--phase NAME] [--save-baseline FILE | --baseline FILE]}"; shift
dry="" phase="" save_bl="" use_bl="" sbase="HEAD"
abspath() { case "$1" in /*|[A-Za-z]:[/\\]*) echo "$1" ;; *) echo "$PWD/$1" ;; esac; }   # C:/… is absolute too (Windows)
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) dry="--dry-run"; shift ;;
    --phase) phase="${2:?--phase needs a name}"; shift 2 ;;
    --save-baseline) save_bl="$(abspath "${2:?--save-baseline needs a file}")"; shift 2 ;;
    --baseline) use_bl="$(abspath "${2:?--baseline needs a file}")"; shift 2 ;;
    --base) sbase="${2:?--base needs a revision}"; shift 2 ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done
[ -n "$use_bl" ] && [ ! -f "$use_bl" ] && { echo "baseline not found: $use_bl" >&2; exit 1; }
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
    if [ -n "$(find . \( -name node_modules -o -name .venv -o -name venv -o -name .git \) -prune -o \( -name 'test_*.py' -o -name '*_test.py' \) -print -quit 2>/dev/null)" ]; then
      # no pytest installed: unittest discovery instead of a FAIL that costs Claude a turn to work around
      if [ -z "$PY" ] || "$PY" -c "import pytest" 2>/dev/null; then cmds+=("${PY:-python} -m pytest -q")
      else cmds+=("$PY -m unittest discover -q"); fi
    fi
  fi
  [ -f Cargo.toml ] && cmds+=("cargo test")
  [ -f go.mod ] && cmds+=("go vet ./..." "go test ./...")
  if [ ${#cmds[@]} -eq 0 ] && [ -f Makefile ] && grep -Eq '^test:' Makefile; then cmds+=("make test"); fi
fi

scan=""
[ "${AGY_SECRET_SCAN:-1}" != 0 ] && [ -n "$PY" ] && git rev-parse --git-dir >/dev/null 2>&1 && scan=1
nothing=""
[ ${#cmds[@]} -eq 0 ] && { echo "NOTHING_TO_RUN: add commands to $repo/.agy/verify.cmd"; nothing=1; }
[ -n "$nothing" ] && [ -z "$scan" ] && exit 4   # the secret scan below still runs when there are no checks

tmo="${AGY_VERIFY_TIMEOUT:-20m}"
# time limit: GNU timeout, gtimeout (Homebrew coreutils on macOS), else the bundled python runner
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
fail=0 known=0
[ -n "$save_bl" ] && [ -z "$dry" ] && { mkdir -p "$(dirname "$save_bl")"; : > "$save_bl"; }
failed_before() { [ -n "$use_bl" ] && grep -qxF "FAIL	$1" "$use_bl"; }
for c in ${cmds[@]+"${cmds[@]}"}; do
  if [ "$dry" = "--dry-run" ]; then echo "WOULD_RUN $c"; continue; fi
  # "$BASH", not bash: a native timer on Windows would find System32\bash.exe (WSL) before Git's bash
  log="$(CI=1 ${lim[@]+"${lim[@]}"} "${BASH:-bash}" -c "$c" 2>&1 </dev/null)"; rc=$?
  [ $rc -eq 124 ] && [ ${#lim[@]} -gt 0 ] && log="$log
TIMEOUT after $tmo (watch mode or a hang?)"
  [ -n "$save_bl" ] && { [ $rc -eq 0 ] && printf 'PASS\t%s\n' "$c" || printf 'FAIL\t%s\n' "$c"; } >> "$save_bl"
  if [ $rc -eq 0 ]; then
    echo "PASS $c"
  elif failed_before "$c"; then
    known=$((known + 1))
    echo "KNOWN_FAIL($rc) $c   (failed on the baseline too)"
    printf '%s\n' "$log" | tail -n 10 | sed 's/^/    /'
  else
    fail=1
    echo "FAIL($rc) $c"
    printf '%s\n' "$log" | tail -n 40 | sed 's/^/    /'
  fi
done
if [ -n "$scan" ]; then
  if [ "$dry" = "--dry-run" ]; then echo "WOULD_RUN secret scan vs $sbase"
  else
    slog="$("$PY" "$HERE/secrets.py" . --base "$sbase" 2>&1)"; src=$?
    if command -v gitleaks >/dev/null 2>&1; then   # extra rules; v8.19+ reads a diff on stdin
      glog="$(git diff "$sbase" | gitleaks stdin --no-banner --redact 2>&1)"; grc=$?
      [ $grc -eq 1 ] && { src=1; slog="$slog
gitleaks:
$glog"; }
    fi
    if [ $src -eq 0 ]; then echo "PASS secret scan vs $sbase"
    else fail=1; echo "FAIL secret scan vs $sbase"; printf '%s\n' "$slog" | tail -n 30 | sed 's/^/    /'; fi
  fi
fi
[ "$dry" = "--dry-run" ] && exit 0
[ -n "$nothing" ] && { [ $fail -ne 0 ] && exit 1; exit 4; }
[ $known -gt 0 ] && echo "note: $known command(s) failed on the baseline too and were not counted; check they did not get worse"
[ -n "$save_bl" ] && echo "baseline saved: $save_bl"
exit $fail
