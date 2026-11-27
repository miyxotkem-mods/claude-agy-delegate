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
if [ "$1" = models ]; then printf '%b' "${MODELS:-gemini-4-hydrogen-low	Gemini 4 Hydrogen (Low)
}"; exit 0; fi
case "$STUB" in
  ok)   echo '{"conversation_id":"c1","status":"SUCCESS","response":"r","num_turns":1,"duration_seconds":2,"usage":{"total_tokens":9},"structured_output":{"status":"done","files_changed":["a.py"],"commands_run":[],"out_of_scope_edits":[],"unsure":[],"summary":"Đà Nẵng đ"}}' ;;
  nostruct) echo '{"conversation_id":"c1","status":"SUCCESS","response":"plain text"}' ;;
  crash) echo "boom" >&2; exit 7 ;;
esac
EOF
chmod +x "$T/agy"
mkdir -p "$T/repo"; echo "do it" > "$T/brief.md"
export AGY_DELEGATE_CACHE="$T/cache"
run() { STUB="$1" AGY="$T/agy" bash "$HERE/delegate.sh" --repo "$T/repo" --name t --brief "$T/brief.md" --tier trivial > "$T/out.txt" 2>&1; echo $?; }

check "delegate ok exits 0"            0 "$(run ok)"
check "delegate prints conversation id" 1 "$(grep -c '^conversation_id=c1$' "$T/out.txt")"
check "delegate prints report"          1 "$(grep -c '^report={"status": "done"' "$T/out.txt")"
check "delegate no structured -> 3"     3 "$(run nostruct)"
check "delegate agy crash -> 2"         2 "$(run crash)"
check "delegate bad tier -> 1"           1 "$(AGY="$T/agy" bash "$HERE/delegate.sh" --repo "$T/repo" --name t --brief "$T/brief.md" --tier huge >/dev/null 2>&1; echo $?)"
check "delegate bad name -> 1"          1 "$(AGY="$T/agy" bash "$HERE/delegate.sh" --repo "$T/repo" --name 'a b' --brief "$T/brief.md" --tier trivial >/dev/null 2>&1; echo $?)"

# verify.sh
mkdir -p "$T/node" "$T/py/tests" "$T/empty" "$T/custom/.agy"
echo '{"scripts":{"test":"x","lint":"y"}}' > "$T/node/package.json"; touch "$T/node/pnpm-lock.yaml"
check "verify detects pnpm lint+test"   "WOULD_RUN pnpm run lint|WOULD_RUN pnpm run test" "$(bash "$HERE/verify.sh" "$T/node" --dry-run | paste -sd'|')"
touch "$T/py/pyproject.toml" "$T/py/tests/test_a.py"
check "verify detects pytest"           1 "$(bash "$HERE/verify.sh" "$T/py" --dry-run | grep -Ec '^WOULD_RUN python3? -m pytest -q$')"
echo '{"dependencies":{"test":"1.0"},"scripts":{"build":"x"}}' > "$T/node/package.json"
check "verify ignores dependency named test" "WOULD_RUN pnpm run build" "$(bash "$HERE/verify.sh" "$T/node" --dry-run)"
check "verify nothing -> 4"             4 "$(bash "$HERE/verify.sh" "$T/empty" >/dev/null; echo $?)"
printf 'true\r\n# comment\n' > "$T/custom/.agy/verify.cmd"
check "verify.cmd pass -> 0"            0 "$(bash "$HERE/verify.sh" "$T/custom" >/dev/null; echo $?)"
printf 'true\nfalse\n' > "$T/custom/.agy/verify.cmd"
check "verify.cmd fail -> 1"            1 "$(bash "$HERE/verify.sh" "$T/custom" >/dev/null; echo $?)"

check "delegate prints model"           1 "$(grep -c '^model=gemini-4-hydrogen-low$' "$T/out.txt")"

# pick-model.sh: tier -> most fitting (model, effort) on the plan (fresh cache per case)
pick() { rm -rf "$T/cache"; MODELS="$1" AGY="$T/agy" bash "$HERE/pick-model.sh" "${@:2}" 2>/dev/null; }
L_CN='gemini-4-neon-low\tN\ngemini-4-neon-high\tN\ngemini-4-carbon-low\tC\ngemini-4-carbon-medium\tC\ngemini-4-carbon-high\tC\ngemini-3.8-flash-low\tF\nclaude-opus-4-6-thinking\tX\n'
L_HF='gemini-4-hydrogen-low\tH\ngemini-4-hydrogen-medium\tH\ngemini-4-hydrogen-high\tH\ngemini-4-hydrogen-xhigh\tH\ngemini-3.8-flash-low\tF\ngemini-3.8-flash-medium\tF\ngemini-3.8-flash-high\tF\n'
check "pick: trivial uses cheap flash"     gemini-3.8-flash-medium "$(pick "$L_HF" --tier trivial)"
check "pick: complex on hydrogen plan"    gemini-4-hydrogen-xhigh "$(pick "$L_HF" --tier complex)"
check "pick: simple on hydrogen plan"     gemini-4-hydrogen-low   "$(pick "$L_HF" --tier simple)"
check "pick: moderate skips neon-medium"  gemini-4-carbon-low     "$(pick "$L_CN" --tier moderate)"
check "pick: simple on carbon/neon plan"  gemini-4-neon-low       "$(pick "$L_CN" --tier simple)"
check "pick: scout on carbon plan"         gemini-3.8-flash-low    "$(pick "$L_CN" --tier scout)"
check "pick: hard -> nearest effort"       gemini-4-carbon-high    "$(pick "$L_CN" --tier hard)"
echo '{"tiers":{"simple":[["gemini-4-neon","high"]]}}' > "$T/user.json"
check "pick: user config retunes tier"     gemini-4-neon-high      "$(AGY_DELEGATE_CONFIG="$T/user.json" pick "$L_CN" --tier simple)"
check "pick: unknown plan fallback"        gemini-5-zeta-low       "$(pick 'gemini-5-zeta-low\tZ\n' --tier complex)"
check "pick: nothing usable -> 2"          2 "$(pick 'claude-opus-4-6-thinking\tX\n' --tier simple >/dev/null; echo $?)"
check "pick: bad tier -> 1"                1 "$(pick "$L_CN" --tier huge >/dev/null; echo $?)"

# worktree.sh: parallel phases on separate branches
G="$T/proj"; W="$HERE/worktree.sh"
mkdir -p "$G" && cd "$G" && git init -q -b main && git config user.email t@t && git config user.name t
printf 'a\n' > a.txt; printf 'b\n' > b.txt; printf 'x\n' > shared.txt; git add -A && git commit -qm init
WA=$(bash "$W" add "$G" pa); WB=$(bash "$W" add "$G" pb)
check "worktree add makes dirs"          "yes" "$([ -d "$WA" ] && [ -d "$WB" ] && echo yes)"
echo a2 >> "$WA/a.txt"; echo b2 >> "$WB/b.txt"
check "merge refuses uncommitted"        1 "$(bash "$W" merge "$G" pa >/dev/null 2>&1; echo $?)"
bash "$W" commit "$G" pa "phase a" >/dev/null; bash "$W" commit "$G" pb "phase b" >/dev/null
check "merge phase a"                    0 "$(bash "$W" merge "$G" pa >/dev/null; echo $?)"
check "merge phase b (disjoint files)"   0 "$(bash "$W" merge "$G" pb >/dev/null; echo $?)"
check "both changes on main"             "a2 b2" "$(tail -1 "$G/a.txt") $(tail -1 "$G/b.txt")"
check "remove merged phase"              0 "$(bash "$W" remove "$G" pa >/dev/null; echo $?)"
WC=$(bash "$W" add "$G" pc); WD=$(bash "$W" add "$G" pd)
echo c > "$WC/shared.txt"; echo d > "$WD/shared.txt"
bash "$W" commit "$G" pc "c" >/dev/null; bash "$W" commit "$G" pd "d" >/dev/null
bash "$W" merge "$G" pc >/dev/null
check "overlapping phase -> conflict 5"  5 "$(bash "$W" merge "$G" pd >/dev/null; echo $?)"
check "conflict merge was aborted"       "" "$(git -C "$G" status --porcelain)"
check "remove unmerged refuses"          1 "$(bash "$W" remove "$G" pd >/dev/null 2>&1; echo $?)"
check "remove unmerged --force"          0 "$(bash "$W" remove "$G" pd --force >/dev/null; echo $?)"

# verify.sh --phase, read from the main checkout inside a worktree
mkdir -p "$G/.agy"; echo 'false' > "$G/.agy/verify.cmd"; echo 'true' > "$G/.agy/verify-pe.cmd"
WE=$(cd "$G" && bash "$W" add "$G" pe)
check "worktree uses main verify.cmd"    1 "$(bash "$HERE/verify.sh" "$WE" >/dev/null 2>&1; echo $?)"
check "worktree uses verify-PHASE.cmd"   0 "$(bash "$HERE/verify.sh" "$WE" --phase pe >/dev/null 2>&1; echo $?)"
bash "$W" remove "$G" pe --force >/dev/null
cd "$HERE"

# delegate.sh: model retired while the model list was cached -> refresh and retry once
cat > "$T/agy2" <<'EOF2'
#!/usr/bin/env bash
if [ "$1" = models ]; then
  [ -f "$RETIRED" ] || printf 'gemini-3.8-flash-medium\tF\n'
  printf 'gemini-4-hydrogen-low\tH\n'; exit 0
fi
m=""; while [ $# -gt 0 ]; do [ "$1" = --model ] && m="$2"; shift; done
if [ -f "$RETIRED" ] && [ "${m#gemini-3.8-flash}" != "$m" ] || [ "$m" = gemini-9-fake-low ]; then
  echo "error: invalid model selection: model $m is not recognized as a known model" >&2
  echo '{"conversation_id":"","status":"ERROR","response":""}'; exit 1
fi
echo '{"conversation_id":"c2","status":"SUCCESS","response":"r","structured_output":{"status":"done","files_changed":[],"commands_run":[],"out_of_scope_edits":[],"unsure":[],"summary":"s"}}'
EOF2
chmod +x "$T/agy2"; rm -rf "$T/cache"; export RETIRED="$T/retired"
AGY="$T/agy2" bash "$HERE/pick-model.sh" --tier trivial >/dev/null 2>&1   # caches a list that still has flash
touch "$RETIRED"
d2() { AGY="$T/agy2" bash "$HERE/delegate.sh" --repo "$T/repo" --name r --brief "$T/brief.md" "$@" > "$T/out2.txt" 2>&1; echo $?; }
check "retired model: retry succeeds"     0 "$(d2 --tier trivial)"
check "retired model: switched model"     "model=gemini-3.8-flash-medium|model=gemini-4-hydrogen-low" "$(grep '^model=' "$T/out2.txt" | paste -sd'|')"
check "forced unknown model: no retry"    2 "$(d2 --model gemini-9-fake-low)"
check "forced unknown model: one attempt" 1 "$(grep -c '^model=' "$T/out2.txt")"

# --- regressions for bugs found in review ---
cat > "$T/agy3" <<'EOF3'
#!/usr/bin/env bash
if [ "$1" = models ]; then [ -f "${GONE:-/nonexistent}" ] || printf 'gemini-4-hydrogen-low\tH\n'; printf 'gemini-4-neon-low\tN\n'; exit 0; fi
OK='"status":"done","files_changed":[],"commands_run":[],"out_of_scope_edits":[],"unsure":[],"summary":"s"'
ok() { echo "{\"conversation_id\":\"c\",\"status\":\"SUCCESS\",\"structured_output\":{$OK}}"; }
case "$STUB" in
  args)      echo "$*" > "$ARGS_OUT"; ok ;;
  nullusage) echo "{\"conversation_id\":\"c\",\"status\":\"SUCCESS\",\"usage\":null,\"duration_seconds\":null,\"structured_output\":{$OK}}" ;;
  badenum)   echo '{"conversation_id":"c","status":"SUCCESS","structured_output":{"status":"yolo","files_changed":[],"commands_run":[],"out_of_scope_edits":[],"unsure":[],"summary":"s"}}' ;;
  missing)   echo '{"conversation_id":"c","status":"SUCCESS","structured_output":{"status":"done"}}' ;;
  commit)    echo z >> f.txt; git commit -qam sneaky; ok ;;
  branch)    git checkout -q -b elsewhere; echo z >> f.txt; git commit -qam sneaky; ok ;;
  edit)      echo z >> f.txt; ok ;;
  edit_real) echo z >> "$REAL/f.txt"; ok ;;
  pwdpath)   echo "{\"conversation_id\":\"c\",\"status\":\"SUCCESS\",\"structured_output\":{\"status\":\"done\",\"files_changed\":[\"$PWD/f.txt\"],\"commands_run\":[],\"out_of_scope_edits\":[],\"unsure\":[],\"summary\":\"s\"}}" ;;
  tamper)    echo true > .agy/verify.cmd; ok ;;
  delctl)    rm -f .agy/verify.cmd; ok ;;
  brief)     echo hacked > "$BRIEF_PATH"; ok ;;
  newown)    echo true > .agy/verify-g.cmd; ok ;;
  newother)  echo true > .agy/verify-other.cmd; ok ;;
  plan)      echo '{"phases":[]}' > .agy/plan.json; ok ;;
  unknown)   m=""; while [ $# -gt 0 ]; do [ "$1" = --model ] && m="$2"; shift; done
             if [ "$m" = gemini-4-hydrogen-low ]; then touch "$GONE"; echo "Error: Unknown model '$m'" >&2; exit 1; fi; ok ;;
esac
EOF3
chmod +x "$T/agy3"; rm -rf "$T/cache"
R="$T/rg"; mkdir -p "$R" && git -C "$R" init -q && git -C "$R" config user.email t@t && git -C "$R" config user.name t
echo a > "$R/f.txt"; echo .agy/ > "$R/.gitignore"; git -C "$R" add -A && git -C "$R" commit -qm i
B0="$(git -C "$R" rev-parse HEAD)"
d3() { STUB="$1" AGY="$T/agy3" BRIEF_PATH="$T/brief.md" REAL="$R" bash "$HERE/delegate.sh" --repo "${REPO:-$R}" --name g --brief "$T/brief.md" --tier simple "${@:2}" > "$T/out3.txt" 2>&1; echo $?; }
clean() { git -C "$R" checkout -q main 2>/dev/null || git -C "$R" checkout -q master; git -C "$R" reset -q --hard "$B0"; git -C "$R" clean -qfd; rm -rf "$R/.agy"; }
check "relative --repo -> absolute --add-dir" 0 "$(cd "$T" && ARGS_OUT="$T/args.txt" REPO=rg d3 args >/dev/null; grep -c -- "--add-dir rg " "$T/args.txt")"
check "null usage/duration does not crash"   0 "$(d3 nullusage)"
check "report enum is validated -> 3"        3 "$(d3 badenum)"
check "report required keys checked -> 3"    3 "$(d3 missing)"
check "prints base sha"                      1 "$(d3 nullusage >/dev/null; grep -c "^base=$B0$" "$T/out3.txt")"
# worker commits are undone, the change stays visible
check "worker commit -> exit 0"              0 "$(d3 commit)"
check "worker commit undone (HEAD = base)"   "$B0" "$(git -C "$R" rev-parse HEAD)"
check "worker commit change kept, staged"    "f.txt" "$(git -C "$R" diff --cached --name-only)"
check "worker commit is reported"            1 "$(grep -c '^HEAD_MOVED: worker committed' "$T/out3.txt")"
clean
check "worker switched branch -> 8"          8 "$(d3 branch)"
clean
# read-only: worker gets a throwaway copy
check "read-only edit -> 7"                  7 "$(d3 edit --read-only)"
check "read-only edit: real repo untouched"  "" "$(git -C "$R" status --porcelain)"
check "read-only: throwaway copy removed"    1 "$(git -C "$R" worktree list | wc -l | tr -d ' ')"
check "read-only edit in real repo -> 7"     7 "$(d3 edit_real --read-only)"
clean
check "read-only clean run -> 0"             0 "$(d3 nullusage --read-only)"
check "read-only report paths -> real repo"  1 "$(d3 pwdpath --read-only >/dev/null; grep -c "\"$R/f.txt\"" "$T/out3.txt")"
N="$T/nogit"; mkdir -p "$N"
check "read-only outside git still runs"     0 "$(REPO="$N" d3 nullusage --read-only)"
# control files are restored / quarantined
mkdir -p "$R/.agy"; echo 'false' > "$R/.agy/verify.cmd"
check "verify.cmd tamper -> 6"               6 "$(d3 tamper)"
check "verify.cmd tamper restored"           "false" "$(cat "$R/.agy/verify.cmd")"
check "verify.cmd delete -> 6, restored"     "6 false" "$(d3 delctl) $(cat "$R/.agy/verify.cmd")"
echo "do it" > "$T/brief.md"
check "brief tamper -> 6, restored"          "6 do it" "$(d3 brief) $(cat "$T/brief.md")"
check "new verify-NAME.cmd -> 6, moved aside" "6 no" "$(d3 newown) $([ -f "$R/.agy/verify-g.cmd" ] && echo yes || echo no)"
check "new verify-other.cmd -> warn only"    "0 1" "$(d3 newother) $(grep -c '^CONTROL_FILE_NEW' "$T/out3.txt")"
echo '{"phases":[1]}' > "$R/.agy/plan.json"
check "plan.json change reported, exit 0"    "0 1" "$(d3 plan) $(grep -c '^PLAN_CHANGED' "$T/out3.txt")"
clean
# retired model with other error wording -> refresh and retry once
check "retired model, other wording -> retry" "0 model=gemini-4-neon-low" "$(rm -rf "$T/cache"; GONE="$T/gone" d3 unknown) $(grep '^model=' "$T/out3.txt" | tail -1)"

# pick-model --list agrees with --tier (nearest-effort fallback)
check "pick --list matches --tier"  "gemini-4-hydrogen-high" "$(rm -rf "$T/cache"; MODELS='gemini-4-hydrogen-high\tH\n' AGY="$T/agy" bash "$HERE/pick-model.sh" --list 2>/dev/null | awk '$1=="complex"{print $2}')"
echo '{"tiers":{"simple":[["gemini-4-neon"]]}}' > "$T/bad.json"
check "pick: bad user config ignored"   gemini-4-neon-low "$(AGY_DELEGATE_CONFIG="$T/bad.json" pick "$L_CN" --tier simple)"

# verify.sh: per-command timeout and CI=1
mkdir -p "$T/slow/.agy"; printf 'sleep 5\n' > "$T/slow/.agy/verify.cmd"
check "verify timeout -> 1"   1 "$(AGY_VERIFY_TIMEOUT=1s bash "$HERE/verify.sh" "$T/slow" >/dev/null 2>&1; echo $?)"
# a child that keeps the output pipe open must be killed too, with every timer
printf 'sleep 8 & sleep 8; true\n' > "$T/slow/.agy/verify.cmd"
for tm in auto python; do
  t0=$SECONDS; r=$(AGY_VERIFY_TIMER=$tm AGY_VERIFY_TIMEOUT=1s bash "$HERE/verify.sh" "$T/slow" 2>&1); rc=$?
  check "verify timer=$tm kills the process group" "1 fast TIMEOUT" "$rc $([ $((SECONDS - t0)) -lt 6 ] && echo fast || echo slow) $(printf '%s' "$r" | grep -o 'TIMEOUT' | head -1)"
done
check "timeout.py passes exit code"   3 "$(python3 "$HERE/timeout.py" 5s bash -c 'exit 3'; echo $?)"
check "timeout.py bad duration -> 1"  1 "$(python3 "$HERE/timeout.py" 5x true 2>/dev/null; echo $?)"
printf 'sleep 5\n' > "$T/slow/.agy/verify.cmd"
printf '[ "$CI" = 1 ]\n' > "$T/slow/.agy/verify.cmd"
check "verify sets CI=1"      0 "$(bash "$HERE/verify.sh" "$T/slow" >/dev/null 2>&1; echo $?)"

# worktree.sh: dirty main tree, re-add after interruption, --into
WF=$(bash "$W" add "$G" pf); echo f >> "$WF/a.txt"; bash "$W" commit "$G" pf "f" >/dev/null
echo dirty >> "$G/b.txt"
check "merge refuses dirty main tree -> 1"  1 "$(bash "$W" merge "$G" pf >/dev/null 2>&1; echo $?)"
git -C "$G" checkout -q b.txt
check "re-add existing phase reuses it"     "$WF" "$(bash "$W" add "$G" pf 2>/dev/null)"
check "merge --into wrong branch -> 1"      1 "$(bash "$W" merge "$G" pf --into nope >/dev/null 2>&1; echo $?)"
check "merge --into right branch -> 0"      0 "$(bash "$W" merge "$G" pf --into main >/dev/null 2>&1; echo $?)"
bash "$W" remove "$G" pf >/dev/null
# worktree dir lost (crash, manual rm) but branch agy/PHASE kept -> add reattaches it, work preserved
WG=$(bash "$W" add "$G" pg); echo g >> "$WG/a.txt"; bash "$W" commit "$G" pg "g" >/dev/null
rm -rf "$WG"
check "re-add after lost dir reattaches"    "$WG" "$(bash "$W" add "$G" pg 2>/dev/null)"
check "reattached branch keeps its commit"  "g" "$(tail -1 "$WG/a.txt")"
bash "$W" remove "$G" pg --force >/dev/null

# pick-model.sh: 10 workers refreshing an empty cache at once. Each `agy models` call prints lines of a
# different length, slowly, so a shared temp file gets interleaved (the old code failed this every run).
cat > "$T/agyslow" <<'EOF4'
#!/usr/bin/env bash
[ "$1" = models ] || exit 1
pad=$(printf '%*s' $((RANDOM % 40)) '' | tr ' ' N)
printf 'gemini-4-neon-medium\t%s\n' "$pad"; sleep 0.$((RANDOM % 5)); printf 'gemini-4-hydrogen-low\tH%s\n' "$pad"
EOF4
chmod +x "$T/agyslow"; pbad=0
for run in 1 2 3; do
  rm -rf "$T/cache"
  for i in 1 2 3 4 5 6 7 8 9 10; do AGY="$T/agyslow" bash "$HERE/pick-model.sh" --tier moderate > "$T/par$i.txt" 2>/dev/null & done; wait
  [ "$(cat "$T"/par*.txt | grep -c '^gemini-4-neon-medium$')" = 10 ] &&
  [ "$(grep -Ec $'^gemini-4-(neon-medium\tN*|hydrogen-low\tHN*)$' "$T/cache/models.txt")" = 2 ] &&
  [ "$(wc -l < "$T/cache/models.txt" | tr -d ' ')" = 2 ] &&
  [ "$(ls "$T/cache" | grep -vc '^models.txt$')" = 0 ] || pbad=$((pbad+1))
done
check "parallel cache refresh: all picks ok, cache intact, no temp files (3 runs)" 0 "$pbad"

[ $fails -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
