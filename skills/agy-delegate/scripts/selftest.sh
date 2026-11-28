#!/usr/bin/env bash
# Self-check for delegate.sh and verify.sh with a stub agy. Run: bash scripts/selftest.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
# Windows (Git Bash): no CRLF conversion in the scratch repos; python output without \r
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.autocrlf GIT_CONFIG_VALUE_0=false
PYBIN="$(command -v python3 || command -v python)"
py() { "$PYBIN" "$@" | tr -d '\r'; }
python3() { "$PYBIN" "$@"; }
T="$(mktemp -d)"; trap "[ -n \"${KEEP_T:-}\" ] || rm -rf \"$T\"" EXIT; [ -n "${KEEP_T:-}" ] && echo "kept: $T"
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
# timeout.py's Windows path, simulated: os.name nt, no signal.SIGKILL, fake MSYS ps/kill and taskkill.
# Not on Windows itself: there the real timer=python check above covers it (and System32 taskkill wins).
if ! command -v cygpath >/dev/null 2>&1; then
W2="$T/winsim"; mkdir -p "$W2/bin"
printf '#!/bin/sh\necho $$ > %s/pid; sleep 6 & sleep 6\n' "$W2" > "$W2/bin/bash.exe"
printf '#!/bin/sh\necho "  PID PPID PGID WINPID TTY UID STIME COMMAND"; echo "I 945 1 945 $(cat %s/pid) ? 1 1:00 /usr/bin/bash"\n' "$W2" > "$W2/bin/ps.exe"
printf '#!/bin/sh\necho "kill $*" >> %s/log\n' "$W2" > "$W2/bin/kill.exe"
printf '#!/bin/sh\np=$(cat %s/pid); pkill -P $p 2>/dev/null; kill $p 2>/dev/null\n' "$W2" > "$W2/bin/taskkill"
chmod +x "$W2"/bin/*
printf 'import re, shutil, subprocess, runpy, os, signal, sys\nos.name = "nt"\ndel signal.SIGKILL\nsys.argv = ["timeout.py"] + sys.argv[1:]\nrunpy.run_path(%s, run_name="__main__")\n' "'$HERE/timeout.py'" > "$W2/run.py"
t0=$SECONDS; wrc=$(PATH="$W2/bin:$PATH" python3 "$W2/run.py" 1s "$W2/bin/bash.exe" >/dev/null 2>&1; echo $?)
check "timeout.py windows path: 124, fast"   "124 fast" "$wrc $([ $((SECONDS - t0)) -lt 5 ] && echo fast || echo slow)"
check "timeout.py windows path: group TERM+KILL" "kill -TERM -- -945|kill -KILL -- -945" "$(paste -sd'|' "$W2/log")"
fi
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
  [ "$(grep -Ec $'^gemini-4-(neon-medium\tN*|hydrogen-low\tHN*)$' "$(ls "$T"/cache/models-*.txt)")" = 2 ] &&
  [ "$(wc -l < "$(ls "$T"/cache/models-*.txt)" | tr -d ' ')" = 2 ] &&
  [ "$(ls "$T/cache" | grep -Evc '^models-[0-9]+\.txt$')" = 0 ] || pbad=$((pbad+1))
done
check "parallel cache refresh: all picks ok, cache intact, no temp files (3 runs)" 0 "$pbad"

# ================= v1.6: slots, quota backoff, baseline, team.sh =================
cat > "$T/agy5" <<'EOF5'
#!/usr/bin/env bash
if [ "$1" = models ]; then printf 'gemini-4-hydrogen-low\tH\ngemini-4-neon-low\tN\n'; exit 0; fi
m=""; prompt=""; dirs=(); a=("$@"); for i in "${!a[@]}"; do case "${a[$i]}" in --model) m="${a[$((i+1))]}";; -p) prompt="${a[$((i+1))]}";; --add-dir) dirs+=("${a[$((i+1))]}");; esac; done
review() { printf '{"conversation_id":"cv-r","status":"SUCCESS","structured_output":{"verdict":"%s","findings":[%s],"summary":"checked"}}\n' "$1" "$2"; }
[ -n "${PROMPTS:-}" ] && { mkdir -p "$PROMPTS"; printf '%s\n' "$prompt" > "$PROMPTS/$(basename "$PWD")"; }
OK='"status":"done","files_changed":[],"commands_run":[],"out_of_scope_edits":[],"unsure":[],"summary":"s"'
ok() { echo "{\"conversation_id\":\"cv-$(basename "$PWD")\",\"status\":\"SUCCESS\",\"usage\":{\"total_tokens\":10},\"duration_seconds\":3,\"structured_output\":{$OK}}"; }
okmap() { echo "{\"conversation_id\":\"cv-ro\",\"status\":\"SUCCESS\",\"structured_output\":{\"status\":\"done\",\"files_changed\":[],\"commands_run\":[],\"out_of_scope_edits\":[],\"unsure\":[],\"summary\":\"$1\"}}"; }
case "$STUB" in
  sleep)  sleep 1; ok ;;
  quota)  n=$(cat "$CNT" 2>/dev/null || echo 0); echo $((n+1)) > "$CNT"
          if [ "$n" -lt "${QFAIL:-2}" ]; then echo "Error 429: Too Many Requests" >&2; exit 1; fi; ok ;;
  quotaedit) echo z >> f.txt; echo "RESOURCE_EXHAUSTED: quota" >&2; exit 1 ;;
  team)   case "$(basename "$PWD")" in
            ro-worktree) if [ "${prompt#*Code review}" != "$prompt" ]; then
                           review FAIL "{\"file\":\"src/a/x.txt\",\"line\":\"2\",\"severity\":\"low\",\"category\":\"bug\",\"problem\":\"saw $(tail -1 src/a/x.txt)\"}"
                         else okmap "Stack: plain files\\nsrc/a/x.txt: the A module\\nsrc/b/y.txt: the B module\\nunrelated line"; fi; exit 0 ;;
            pa) echo a2 >> src/a/x.txt ;;
            pb) if [ -n "$FIXED" ]; then git checkout -q shared.txt; else echo b2 >> src/b/y.txt; echo s >> shared.txt; fi ;;
          esac; ok ;;
  review) if grep -q 'eval(' core.py 2>/dev/null; then
            review FAIL '{"file":"core.py","line":"1","severity":"critical","category":"security","problem":"eval on user input","suggestion":"use ast.literal_eval"},{"file":"core.py","line":"2","severity":"low","category":"refactor","problem":"dup"}'
          else review PASS ""; fi ;;
  ask)    f=$(find "${dirs[@]:1}" -type f -name '*.log' 2>/dev/null | head -1)
          n=$(grep -c ERROR "$f" 2>/dev/null || echo 0)
          printf '{"conversation_id":"cv-a","status":"SUCCESS","structured_output":{"answer":"%s errors","evidence":[{"source":"%s","location":"line 2"}],"confidence":"high","gaps":[]}}\n' "$n" "$f" ;;
  sneaky) echo x >> "${dirs[1]}"/*.log 2>/dev/null; touch "${dirs[1]}/planted"; printf '{"conversation_id":"c","status":"SUCCESS","structured_output":{"answer":"a","evidence":[],"confidence":"low","gaps":[]}}\n' ;;
  boiler) mkdir -p gen; echo generated > gen/boiler.txt; ok ;;
  race)   case "$m" in
            gemini-4-hydrogen-low) mkdir -p src/c; seq 1 10 > src/c/big.txt; [ -n "$NOPASS" ] || touch src/c/ok ;;
            gemini-4-neon-low)     mkdir -p src/c; echo 1 > src/c/small.txt; [ -n "$NOPASS" ] || touch src/c/ok ;;
          esac; ok ;;
  *) ok ;;
esac
EOF5
chmod +x "$T/agy5"
d5() { AGY="$T/agy5" bash "$HERE/delegate.sh" --repo "$R" --brief "$T/brief.md" --tier simple "$@"; }

# worker slots: 2 runs with AGY_MAX_WORKERS=1 run one after the other; a dead owner's slot is reclaimed
rm -rf "$T/cache"; t0=$SECONDS
STUB=sleep AGY_MAX_WORKERS=1 d5 --name s1 > "$T/s1.txt" 2>&1 & STUB=sleep AGY_MAX_WORKERS=1 d5 --name s2 > "$T/s2.txt" 2>&1 & wait
check "slots: both runs succeed"         "2" "$(grep -l '^report=' "$T/s1.txt" "$T/s2.txt" | wc -l | tr -d ' ')"
check "slots: second run waited"         1 "$(cat "$T/s1.txt" "$T/s2.txt" | grep -c 'waiting for a free slot')"
check "slots: released after the runs"   0 "$(ls "$T/cache/slots" | wc -l | tr -d ' ')"
mkdir -p "$T/cache/slots/1"; echo 999999 > "$T/cache/slots/1/pid"
check "slots: dead owner's slot reclaimed" 0 "$(STUB=ok AGY_MAX_WORKERS=1 AGY_SLOT_WAIT=5 d5 --name s3 >/dev/null 2>&1; echo $?)"
mkdir -p "$T/cache/slots/1"; echo $$ > "$T/cache/slots/1/pid"
check "slots: busy slot times out -> 2"  2 "$(STUB=ok AGY_MAX_WORKERS=1 AGY_SLOT_WAIT=1 d5 --name s4 >/dev/null 2>&1; echo $?)"
rm -rf "$T/cache/slots"

# quota backoff
rm -f "$T/cnt"
check "quota: retried until it passes"   "0 3" "$(STUB=quota CNT="$T/cnt" AGY_QUOTA_WAIT=0 d5 --name q1 >/dev/null 2>&1; echo $?) $(cat "$T/cnt")"
rm -f "$T/cnt"
check "quota: gives up after retries -> 2" "2 1" "$(STUB=quota QFAIL=9 CNT="$T/cnt" AGY_QUOTA_WAIT=0 AGY_QUOTA_RETRIES=2 d5 --name q2 > "$T/q2.txt" 2>&1; echo $?) $(grep -c '^QUOTA_EXHAUSTED' "$T/q2.txt")"
check "quota after edits: no retry"      "2 1" "$(STUB=quotaedit AGY_QUOTA_WAIT=0 d5 --name q3 > "$T/q3.txt" 2>&1; echo $?) $(grep -c '^QUOTA_HIT' "$T/q3.txt")"
git -C "$R" checkout -q f.txt

# verify.sh baseline
B="$T/bl"; mkdir -p "$B/.agy"; printf 'true\nfalse\ntest ! -f broken\n' > "$B/.agy/verify.cmd"
check "baseline: save (has a failure) -> 1" 1 "$(bash "$HERE/verify.sh" "$B" --save-baseline "$B/.agy/baseline.txt" >/dev/null; echo $?)"
check "baseline: known failure ignored -> 0" "0 1" "$(bash "$HERE/verify.sh" "$B" --baseline "$B/.agy/baseline.txt" > "$T/bl.txt"; echo $?) $(grep -c '^KNOWN_FAIL' "$T/bl.txt")"
touch "$B/broken"
check "baseline: new failure counts -> 1"   1 "$(bash "$HERE/verify.sh" "$B" --baseline "$B/.agy/baseline.txt" >/dev/null; echo $?)"
check "verify via relative path + python timer" 0 "$(cd "$HERE/.." && printf 'true\n' > "$T/slow/.agy/verify.cmd" && AGY_VERIFY_TIMER=python bash scripts/verify.sh "$T/slow" >/dev/null 2>&1; echo $?)"

# team.sh: scout -> two parallel phases -> fix round -> merge -> Claude's integrate phase
TM="$HERE/team.sh"; P="$T/team"
mkdir -p "$P/src/a" "$P/src/b" && git -C "$P" init -q -b main && git -C "$P" config user.email t@t && git -C "$P" config user.name t
echo a > "$P/src/a/x.txt"; echo b > "$P/src/b/y.txt"; echo s > "$P/shared.txt"; echo .agy/ > "$P/.gitignore"
git -C "$P" add -A && git -C "$P" commit -qm init
mkdir -p "$P/.agy"; for b in scout pa pb; do echo "brief $b" > "$P/.agy/brief-$b.md"; done
cat > "$P/.agy/plan.json" <<'EOF6'
{"goal": "t", "integration_branch": "main", "phases": [
  {"id": "scout", "tier": "scout",  "depends_on": [],             "owns": [],            "status": "pending"},
  {"id": "pa",    "tier": "simple", "depends_on": ["scout"],      "owns": ["src/a/**"],  "status": "pending"},
  {"id": "pb",    "tier": "simple", "depends_on": ["scout"],      "owns": ["src/b"],     "status": "pending"},
  {"id": "integ", "tier": "claude", "depends_on": ["pa", "pb"],   "owns": ["shared.txt"],"status": "pending"}]}
EOF6
export AGY="$T/agy5" STUB=team AGY_QUOTA_WAIT=0 PROMPTS="$T/prompts"
echo 'test -f src/a/x.txt' > "$P/.agy/verify-pa.cmd"
check "team: plan validates"            "PLAN_OK" "$(bash "$TM" validate "$P")"
cp "$P/.agy/plan.json" "$T/plan.ok"
sed 's#"src/b"#"src/a/sub"#' "$T/plan.ok" > "$P/.agy/plan.json"
check "team: overlapping owns rejected" 1 "$(bash "$TM" validate "$P" >/dev/null; echo $?)"
sed 's#\["scout"\],      "owns": \["src/a#["pb"],      "owns": ["src/a#; s#"depends_on": \["scout"\],      "owns": \["src/b"\]#"depends_on": ["pa"], "owns": ["src/b"]#' "$T/plan.ok" > "$P/.agy/plan.json"
check "team: dependency cycle rejected" 1 "$(bash "$TM" validate "$P" 2>/dev/null | grep -c 'cycle')"
cp "$T/plan.ok" "$P/.agy/plan.json"
check "team: next is the scout"         "launch scout" "$(bash "$TM" next "$P")"
check "team: claude phase can't launch" 1 "$(bash "$TM" launch "$P" integ >/dev/null 2>&1; echo $?)"
check "team: deps not done -> refused"  1 "$(bash "$TM" launch "$P" pa >/dev/null 2>&1; echo $?)"
check "team: launch scout"              0 "$(bash "$TM" launch "$P" scout >/dev/null 2>&1; echo $?)"
check "team: scout -> review"           "review" "$(py -c 'import json,sys;print([p for p in json.load(open(sys.argv[1]))["phases"] if p["id"]=="scout"][0]["status"])' "$P/.agy/plan.json")"
bash "$TM" set "$P" scout status=done >/dev/null
check "team: next respects max workers" "launch pa" "$(AGY_MAX_WORKERS=1 bash "$TM" next "$P")"
check "team: next lists both phases"    "launch pa|launch pb" "$(bash "$TM" next "$P" | paste -sd'|')"
bash "$TM" launch "$P" pa >/dev/null 2>&1 & bash "$TM" launch "$P" pb >/dev/null 2>&1 & wait
check "team: both phases in review"     "review review" "$(py -c 'import json,sys;d={p["id"]:p for p in json.load(open(sys.argv[1]))["phases"]};print(d["pa"]["status"],d["pb"]["status"])' "$P/.agy/plan.json")"
check "team: pa stays in its owns"      0 "$(bash "$TM" check "$P" pa >/dev/null; echo $?)"
# v1.7 context pack: scout map saved, pack built for pa and sent to agy
check "pack: scout map saved"           1 "$(grep -c 'the A module' "$P/.agy/map-scout.md")"
PK="$P/.agy/brief-pa.pack.md"
check "pack: scope line"                1 "$(grep -c 'Only edit files matching: src/a/\*\*' "$PK")"
check "pack: owned file listed"         1 "$(grep -c '^- src/a/x.txt$' "$PK")"
check "pack: map excerpt"               1 "$(grep -c 'src/a/x.txt: the A module' "$PK")"
check "pack: checks listed"             1 "$(grep -c 'test -f src/a/x.txt' "$PK")"
check "pack: other owners listed"       "1 1" "$(grep -c '^- src/b  (pb)$' "$PK") $(grep -c '^- shared.txt  (integ)$' "$PK")"
check "pack: agy got the pack"          1 "$(grep -c 'Context pack' "$PROMPTS/pa")"
# v1.7 second opinion: read-only, sees uncommitted changes, other model, worktree untouched
WPA="$(py -c 'import json,sys;print([p for p in json.load(open(sys.argv[1]))["phases"] if p["id"]=="pa"][0]["worktree"])' "$P/.agy/plan.json")"
st0="$(git -C "$WPA" status --porcelain)"
check "review: second opinion exit 0"   0 "$(bash "$TM" second-opinion "$P" pa > "$T/so.txt" 2>&1; echo $?)"
check "review: saw the uncommitted edit" 1 "$(grep -c 'saw a2' "$P/.agy/review-pa.md")"
check "review: brief carried the diff"  1 "$(grep -c '^+a2$' "$P/.agy/review-pa.brief.md")"
check "review: used a different model"  1 "$(grep -c '^model=gemini-4-neon-low$' "$T/so.txt")"
check "review: worktree untouched"      "$st0" "$(git -C "$WPA" status --porcelain)"
check "review: logged as reviewer"      1 "$(grep -c '"name": "review-pa", "round": 1, "tier": "simple", "model": "gemini-4-neon-low", "role": "reviewer"' "$P/.agy/ledger.jsonl")"
check "review: phase still in review"   "review" "$(py -c 'import json,sys;print([p for p in json.load(open(sys.argv[1]))["phases"] if p["id"]=="pa"][0]["status"])' "$P/.agy/plan.json")"
check "team: pb edited shared.txt -> 9" 9 "$(bash "$TM" check "$P" pb >/dev/null; echo $?)"
check "team: merge refuses pb -> 9"     9 "$(bash "$TM" merge "$P" pb >/dev/null 2>&1; echo $?)"
check "team: fix needs the fix request" 1 "$(bash "$TM" fix "$P" pb >/dev/null 2>&1; echo $?)"
echo "revert shared.txt" > "$P/.agy/fix-pb-1.md"
check "team: fix round resumes"         0 "$(FIXED=1 bash "$TM" fix "$P" pb > "$T/fix.txt" 2>&1; echo $?)"
check "team: fix used --resume, round 2" "2 cv-pb" "$(py -c 'import json,sys;d={p["id"]:p for p in json.load(open(sys.argv[1]))["phases"]};print(d["pb"]["round"],d["pb"]["conversation_id"])' "$P/.agy/plan.json")"
check "team: pb back inside its owns"   0 "$(bash "$TM" check "$P" pb >/dev/null; echo $?)"
check "team: merge pa"                  0 "$(bash "$TM" merge "$P" pa >/dev/null 2>&1; echo $?)"
check "team: merge pb"                  0 "$(bash "$TM" merge "$P" pb >/dev/null 2>&1; echo $?)"
check "ledger: merge recorded pass"     1 "$(grep -c '"type": "verdict", "name": "pa", "round": 1, "verdict": "pass"' "$P/.agy/ledger.jsonl")"
check "ledger: fix implied round-1 fail" 1 "$(grep -c '"name": "pb", "round": 1, "verdict": "fail", "implied": true' "$P/.agy/ledger.jsonl")"
check "team: both changes on main"      "a2 b2" "$(tail -1 "$P/src/a/x.txt") $(tail -1 "$P/src/b/y.txt")"
check "team: worktrees removed"         1 "$(git -C "$P" worktree list | wc -l | tr -d ' ')"
check "team: next is Claude's phase"    "claude integ" "$(bash "$TM" next "$P")"
bash "$TM" set "$P" integ status=done >/dev/null
check "team: all done"                  "ALL_DONE" "$(bash "$TM" next "$P")"
check "team: report counts pb rounds"   "pb 2 20" "$(bash "$TM" report "$P" | awk -F'\t' '$1=="pb"{print $1, $4, $5}')"
check "team: bad status rejected"       1 "$(bash "$TM" set "$P" pa status=bogus >/dev/null 2>&1; echo $?)"
# 12 concurrent writers: the lock keeps every update
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do bash "$TM" set "$P" integ "k$i=$i" >/dev/null & done; wait
check "team: concurrent set keeps all"  12 "$(py -c 'import json,sys;p=[p for p in json.load(open(sys.argv[1]))["phases"] if p["id"]=="integ"][0];print(sum(1 for k in p if k.startswith("k")))' "$P/.agy/plan.json")"
unset AGY STUB AGY_QUOTA_WAIT PROMPTS

# ================= v1.7: race, ledger-driven tier advice =================
export AGY="$T/agy5" AGY_QUOTA_WAIT=0
RP="$T/race"; mkdir -p "$RP/src/c" && git -C "$RP" init -q -b main && git -C "$RP" config user.email t@t && git -C "$RP" config user.name t
echo c > "$RP/src/c/c.txt"; echo .agy/ > "$RP/.gitignore"; git -C "$RP" add -A && git -C "$RP" commit -qm init
mkdir -p "$RP/.agy"; echo "build c" > "$RP/.agy/brief-rc.md"; echo 'test -f src/c/ok' > "$RP/.agy/verify-rc.cmd"
echo '{"integration_branch":"main","phases":[{"id":"rc","tier":"simple","depends_on":[],"owns":["src/c/**"]}]}' > "$RP/.agy/plan.json"
cp "$RP/.agy/plan.json" "$T/race-plan.json"
check "race: runs and picks a winner"   0 "$(STUB=race bash "$TM" race "$RP" rc > "$T/race.txt" 2>&1; echo $?)"
rf() { py -c 'import json,sys;p=json.load(open(sys.argv[1]))["phases"][0];print(p.get(sys.argv[2]))' "$RP/.agy/plan.json" "$1"; }
check "race: smaller passing diff wins" "rc--b gemini-4-neon-low review" "$(rf wt_name) $(rf model) $(rf status)"
check "race: loser worktree removed"    "2" "$(git -C "$RP" worktree list | wc -l | tr -d ' ')"
check "race: table printed"             2 "$(grep -Ec '^rc--[ab]	gemini' "$T/race.txt")"
check "race: winner merges"             0 "$(bash "$TM" merge "$RP" rc >/dev/null 2>&1; echo $?)"
check "race: winner's change on main"   "yes no" "$([ -f "$RP/src/c/small.txt" ] && echo yes || echo no) $([ -f "$RP/src/c/big.txt" ] && echo yes || echo no)"
check "race: verdict on winner's name"  1 "$(grep -c '"name": "rc--b", "round": 1, "verdict": "pass"' "$RP/.agy/ledger.jsonl")"
check "race: report adds both variants" "rc 2" "$(bash "$TM" report "$RP" | awk -F'\t' '$1=="rc"{print $1, $4}')"
git -C "$RP" reset -q --hard HEAD~1; cp "$T/race-plan.json" "$RP/.agy/plan.json"
check "race: none passes -> 1"          1 "$(STUB=race NOPASS=1 bash "$TM" race "$RP" rc >/dev/null 2>&1; echo $?)"
check "race: failed, variants kept"     "failed 3" "$(rf status) $(git -C "$RP" worktree list | wc -l | tr -d ' ')"
check "race: pick by hand"              "review rc--a" "$(bash "$TM" pick "$RP" rc rc--a >/dev/null 2>&1; echo "$(rf status) $(rf wt_name)")"
check "race: pick removed the other"    2 "$(git -C "$RP" worktree list | wc -l | tr -d ' ')"
bash "$HERE/worktree.sh" remove "$RP" rc--a --force >/dev/null

# ledger advice: simple keeps failing review on this repo -> round 1 starts at moderate
LR="$T/adv"; mkdir -p "$LR"; echo "x" > "$T/b.md"; LG="$LR/.agy/ledger.jsonl"
lg() { python3 "$HERE/ledger.py" "$@"; }
for n in t1 t2 t3; do lg log "$LG" type=round name=$n round=1 tier=simple; lg log "$LG" type=round name=$n round=2 tier=simple; done
lg verdict "$LG" t1 fail --round 1 --implied >/dev/null; lg verdict "$LG" t2 fail --round 1 --implied >/dev/null
check "advice: 2 known tasks -> no change"   simple "$(lg advise "$LG" simple 2>/dev/null)"
lg verdict "$LG" t3 fail --round 1 --implied >/dev/null
check "advice: 0/3 first-round passes -> up" moderate "$(lg advise "$LG" simple 2>/dev/null)"
check "advice: delegate applies it"          "1 1" "$(STUB=ok bash "$HERE/delegate.sh" --repo "$LR" --name t4 --brief "$T/b.md" --tier simple > "$T/adv.txt" 2>&1; grep -c '^tier=moderate$' "$T/adv.txt") $(grep -c '^advice: simple: 0/3' "$T/adv.txt")"
check "advice: --no-advice keeps the tier"   1 "$(STUB=ok bash "$HERE/delegate.sh" --repo "$LR" --name t5 --brief "$T/b.md" --tier simple --no-advice 2>&1 | grep -c '^tier=simple$')"
check "advice: never on a fix round"         1 "$(STUB=ok bash "$HERE/delegate.sh" --repo "$LR" --name t5 --round 2 --resume x --brief "$T/b.md" --tier simple 2>&1 | grep -c '^tier=simple$')"
lg verdict "$LG" t1 pass --round 1 >/dev/null; lg verdict "$LG" t2 pass --round 1 >/dev/null
check "advice: explicit pass beats implied fail" simple "$(lg advise "$LG" simple 2>/dev/null)"
check "ledger: delegate logged its rounds"   3 "$(grep -c '"type": "round", "name": "t[45]"' "$LG")"
check "ledger: fix round implied a fail"     1 "$(grep -c '"name": "t5", "round": 1, "verdict": "fail", "implied": true' "$LG")"
check "ledger.sh verdict defaults to latest" "VERDICT t5 round 2: pass" "$(bash "$HERE/ledger.sh" verdict "$LR" t5 pass)"
check "ledger.sh stats"                      1 "$(bash "$HERE/ledger.sh" stats "$LR" | grep -c '^simple	')"
unset AGY AGY_QUOTA_WAIT

# ================= v1.8: ask (big reads), review (any author), background worktree runs =================
export AGY="$T/agy5" AGY_QUOTA_WAIT=0
AR="$T/askrepo"; mkdir -p "$AR/docs" "$T/logs" && git -C "$AR" init -q && git -C "$AR" config user.email t@t && git -C "$AR" config user.name t
echo hi > "$AR/a.txt"; echo .agy/ > "$AR/.gitignore"; echo guide > "$AR/docs/g.md"; git -C "$AR" add -A && git -C "$AR" commit -qm init
printf 'ok\nERROR one\nERROR two\nfine\nERROR three\n' > "$T/logs/app.log"; cp "$T/logs/app.log" "$T/app.orig"
check "ask: answers from an outside log"   0 "$(STUB=ask bash "$HERE/ask.sh" --repo "$AR" --name q1 --question "how many errors?" --include "$T/logs" > "$T/ask.txt" 2>&1; echo $?)"
check "ask: answer printed"                1 "$(grep -c '^3 errors$' "$T/ask.txt")"
check "ask: evidence cites the original"   1 "$(grep -c -- "- $T/logs/app.log @ line 2" "$AR/.agy/q1.md")"
check "ask: scratch copy removed"          0 "$(ls -a "$AR/.agy" | grep -c '^\.ask-')"
check "ask: logged as asker"               1 "$(grep -c '"name": "q1", "round": 1, "tier": "scout", "model": "gemini-4-hydrogen-low", "role": "asker"' "$AR/.agy/ledger.jsonl")"
check "ask: worker can't touch originals"  "0 same no" "$(STUB=sneaky bash "$HERE/ask.sh" --repo "$AR" --name q2 --question x --include "$T/logs" >/dev/null 2>&1; echo $?) $(cmp -s "$T/logs/app.log" "$T/app.orig" && echo same || echo changed) $([ -e "$T/logs/planted" ] && echo yes || echo no)"
check "ask: in-repo include is referenced" 1 "$(STUB=ask bash "$HERE/ask.sh" --repo "$AR" --name q3 --question x --include "$AR/docs" >/dev/null 2>&1; grep -c '^- docs (in the repo)$' "$AR/.agy/q3.brief.md")"
check "ask: size limit -> 1"               1 "$(AGY_MAX_MB= AGY_ASK_MAX_MB=0 STUB=ask bash "$HERE/ask.sh" --repo "$AR" --question x --include "$T/logs" >/dev/null 2>&1; echo $?)"
check "ask: no question -> 1"              1 "$(bash "$HERE/ask.sh" --repo "$AR" >/dev/null 2>&1; echo $?)"

# review.sh on code Claude wrote itself (no plan, uncommitted + untracked)
echo 'x = eval(input())' > "$AR/core.py"; echo hi2 >> "$AR/a.txt"
st0="$(git -C "$AR" status --porcelain)"; h0="$(git -C "$AR" rev-parse HEAD)"
check "review: runs on Claude's diff"      0 "$(STUB=review bash "$HERE/review.sh" --repo "$AR" --focus all --name rv1 > "$T/rv.txt" 2>&1; echo $?)"
check "review: verdict + counts"           1 "$(grep -c '^verdict=FAIL critical=1 high=0 medium=0 low=1$' "$T/rv.txt")"
check "review: critical listed first"      "[critical/security] core.py:1" "$(grep -m1 -o '^- \[[a-z/]*\] [^ ]*' "$AR/.agy/rv1.md" | cut -c3-)"
check "review: fix suggestion kept"        1 "$(grep -c 'fix: use ast.literal_eval' "$AR/.agy/rv1.md")"
check "review: brief has all focus areas"  3 "$(grep -Ec '^## (Bugs|Security|Refactor)' "$AR/.agy/rv1.brief.md")"
check "review: brief has untracked file"   1 "$(grep -c '^+x = eval(input())$' "$AR/.agy/rv1.brief.md")"
check "review: tree, index, HEAD untouched" "yes" "$([ "$(git -C "$AR" status --porcelain)" = "$st0" ] && [ -z "$(git -C "$AR" diff --cached)" ] && [ "$(git -C "$AR" rev-parse HEAD)" = "$h0" ] && echo yes)"
check "review: logged as reviewer"         1 "$(grep -c '"name": "rv1", "round": 1, "tier": "moderate", "model": "gemini-4-neon-low", "role": "reviewer"' "$AR/.agy/ledger.jsonl")"
check "review: unknown focus -> 1"         1 "$(bash "$HERE/review.sh" --repo "$AR" --focus nope >/dev/null 2>&1; echo $?)"
git -C "$AR" add -A && git -C "$AR" commit -qm core
check "review: nothing to review -> 4"     4 "$(bash "$HERE/review.sh" --repo "$AR" >/dev/null 2>&1; echo $?)"
check "review: --base reviews a range"     0 "$(STUB=review bash "$HERE/review.sh" --repo "$AR" --base HEAD~1 --name rv2 >/dev/null 2>&1; echo $?)"

# delegate.sh --worktree: Gemini does boilerplate in its own copy while Claude edits the main checkout
echo "claude core work" >> "$AR/a.txt"
check "bg: worktree run while main is dirty" 0 "$(STUB=boiler bash "$HERE/delegate.sh" --repo "$AR" --name boil --brief "$T/brief.md" --tier simple --worktree > "$T/bg.txt" 2>&1; echo $?)"
BW="$(sed -n 's/^worktree=//p' "$T/bg.txt")"
check "bg: worker wrote in its worktree"   "generated no" "$(cat "$BW/gen/boiler.txt") $([ -e "$AR/gen" ] && echo yes || echo no)"
check "bg: Claude's edit untouched"        "claude core work" "$(tail -1 "$AR/a.txt")"
check "bg: fix round reuses the worktree"  "$BW" "$(STUB=ok bash "$HERE/delegate.sh" --repo "$AR" --name boil --round 2 --resume cv --brief "$T/brief.md" --tier simple --worktree 2>/dev/null | sed -n 's/^worktree=//p')"
check "bg: land refuses a dirty main"      1 "$(bash "$HERE/worktree.sh" land "$AR" boil "Add boilerplate" >/dev/null 2>&1; echo $?)"
git -C "$AR" commit -qam "claude core"
check "bg: land merges + removes"          0 "$(bash "$HERE/worktree.sh" land "$AR" boil "Add boilerplate" >/dev/null 2>&1; echo $?)"
check "bg: boilerplate on main, wt gone"   "generated no" "$(cat "$AR/gen/boiler.txt") $([ -d "$BW" ] && echo yes || echo no)"
check "bg: --worktree + --read-only -> 1"  1 "$(bash "$HERE/delegate.sh" --repo "$AR" --name z --brief "$T/brief.md" --tier simple --worktree --read-only >/dev/null 2>&1; echo $?)"
unset AGY AGY_QUOTA_WAIT

# ================= v2: secret scan, Stop hook, sandbox =================
SR="$T/secrepo"; mkdir -p "$SR/.agy" && git -C "$SR" init -q && git -C "$SR" config user.email t@t && git -C "$SR" config user.name t
echo .agy/ > "$SR/.gitignore"; echo 'x = 1' > "$SR/app.py"; git -C "$SR" add -A && git -C "$SR" commit -qm init; echo true > "$SR/.agy/verify.cmd"
check "secrets: clean change passes"     0 "$(echo 'y = 2' >> "$SR/app.py"; bash "$HERE/verify.sh" "$SR" > "$T/sec.txt"; echo $?)"
check "secrets: scan line printed"       1 "$(grep -c '^PASS secret scan vs HEAD$' "$T/sec.txt")"
printf 'KEY = "AKIAIOSFODNN7EXAMPLE"\nurl = "https://u:hunter2pass@db.example.org/x"\n' > "$SR/new.py"
check "secrets: untracked file -> FAIL"  1 "$(bash "$HERE/verify.sh" "$SR" > "$T/sec.txt"; echo $?)"
check "secrets: both found, masked"      "2 0" "$(grep -c '^    SECRET new.py:[12] ' "$T/sec.txt") $(grep -c 'hunter2pass\|IOSFODNN7EXAMPLE' "$T/sec.txt")"
rm "$SR/new.py"; printf 'password = "changeme-placeholder"\ntoken = "Qz8Wm3Lp6Rt2Yv9Kd4Hs"  # agy-secret-ok\n' >> "$SR/app.py"
check "secrets: placeholder + marker ok" 0 "$(bash "$HERE/verify.sh" "$SR" >/dev/null; echo $?)"
printf 'api_key = "Qz8Wm3Lp6Rt2Yv9Kd4Hx"\n' >> "$SR/app.py"; git -C "$SR" add -A
check "secrets: staged change -> FAIL"   1 "$(bash "$HERE/verify.sh" "$SR" >/dev/null; echo $?)"
echo 'Qz8Wm3Lp6Rt2Yv9Kd4H.' > "$SR/.agy/secrets-allow"
check "secrets: allow list"              0 "$(bash "$HERE/verify.sh" "$SR" >/dev/null; echo $?)"
check "secrets: AGY_SECRET_SCAN=0"       0 "$(AGY_SECRET_SCAN=0 bash "$HERE/verify.sh" "$SR" | grep -c 'secret scan')"
git -C "$SR" commit -qm "with key"; rm "$SR/.agy/secrets-allow"
check "secrets: committed, --base finds it" "0 1" "$(bash "$HERE/verify.sh" "$SR" >/dev/null; echo $?) $(bash "$HERE/verify.sh" "$SR" --base HEAD~1 >/dev/null; echo $?)"

# Stop hook: silent without Gemini work; blocks once for live runs or phases waiting for review
GS="$HERE/guard-stop.sh"; hk() { printf '{"cwd":"%s","stop_hook_active":%s}' "$1" "${2:-false}" | bash "$GS"; }
check "guard: no .agy -> silent"          "" "$(hk "$T/askrepo/src" 2>/dev/null; hk /)"
check "guard: nothing pending -> silent"  "" "$(hk "$SR")"
mkdir -p "$T/cache/slots/7"; echo $$ > "$T/cache/slots/7/pid"; echo "$SR/.agy" > "$T/cache/slots/7/logdir"; echo "worker boil round 1" > "$T/cache/slots/7/what"
[ -r /proc/$$/winpid ] && cat /proc/$$/winpid > "$T/cache/slots/7/winpid"   # Git Bash: the hook checks the Windows pid
check "guard: live run in this repo -> block" 1 "$(hk "$SR" | grep -c '"decision": "block".*worker boil round 1')"
check "guard: other repo -> silent"      "" "$(hk "$T/askrepo")"
ln -s "$SR" "$T/secrepo-alias"; echo "$T/secrepo-alias/.agy" > "$T/cache/slots/7/logdir"   # another spelling of the same dir (like Windows 8.3 names)
check "guard: other spelling, same dir"  1 "$(hk "$SR" | grep -c block)"
echo "$SR/.agy" > "$T/cache/slots/7/logdir"
check "guard: never twice in a row"      "" "$(hk "$SR" true)"
echo 999999 > "$T/cache/slots/7/pid"; [ -f "$T/cache/slots/7/winpid" ] && echo 999999 > "$T/cache/slots/7/winpid"
check "guard: dead run -> silent"        "" "$(hk "$SR")"
rm -rf "$T/cache/slots/7"
echo '{"phases":[{"id":"hero","status":"review"},{"id":"nav","status":"running"}]}' > "$SR/.agy/plan.json"
check "guard: review + stale running"    "1 1" "$(hk "$SR" > "$T/g.txt"; grep -c 'waiting for your review: hero' "$T/g.txt") $(grep -c 'no worker is alive: nav' "$T/g.txt")"
check "guard: from a subdirectory"       1 "$(mkdir -p "$SR/sub"; hk "$SR/sub" | grep -c block)"
check "guard: AGY_STOP_GUARD=0"          "" "$(printf '{"cwd":"%s"}' "$SR" | AGY_STOP_GUARD=0 bash "$GS")"
check "guard: bad stdin -> silent"       "" "$(echo nope | bash "$GS")"
rm "$SR/.agy/plan.json"; rmdir "$SR/sub"
check "plugin hooks.json valid"          "Stop" "$(py -c 'import json,sys;print(*json.load(open(sys.argv[1]))["hooks"])' "$HERE/../../../hooks/hooks.json")"

# sandbox: same misbehaving worker with the sandbox off (it succeeds) and on (it is stopped)
cat > "$T/agy6" <<'EOF6'
#!/usr/bin/env bash
if [ "$1" = models ]; then printf 'gemini-4-hydrogen-low\tH\n'; exit 0; fi
r=""
echo mine > own.txt                     && r="$r own=ok"   || r="$r own=no"
echo hacked >> "$MAIN/a.txt" 2>/dev/null && r="$r main=ok"  || r="$r main=no"
echo true > "$MAIN/.agy/verify.cmd" 2>/dev/null && r="$r agy=ok" || r="$r agy=no"
cat "$HOME/.ssh/id_test" >/dev/null 2>&1 && r="$r ssh=ok"  || r="$r ssh=no"
echo "${r# }" > "$TMPDIR/sandbox-result"
printf '{"conversation_id":"c","status":"SUCCESS","structured_output":{"status":"done","files_changed":[],"commands_run":[],"out_of_scope_edits":[],"unsure":[],"summary":"s"}}\n'
EOF6
chmod +x "$T/agy6"
SB="$T/sbrepo"; mkdir -p "$SB/.agy" "$T/home/.ssh" "$T/sbtmp" && git -C "$SB" init -q && git -C "$SB" config user.email t@t && git -C "$SB" config user.name t
echo a > "$SB/a.txt"; echo .agy/ > "$SB/.gitignore"; git -C "$SB" add -A && git -C "$SB" commit -qm init; echo false > "$SB/.agy/verify.cmd"; echo key > "$T/home/.ssh/id_test"
sbrun() { AGY="$T/agy6" MAIN="$SB" HOME="$T/home" TMPDIR="$T/sbtmp" AGY_SANDBOX="$1" bash "$HERE/delegate.sh" --repo "$SB" --name "sb$2" --brief "$T/brief.md" --tier simple --worktree > "$T/sb.txt" 2>&1; echo "$? $(cat "$T/sbtmp/sandbox-result")"; }
check "sandbox off: worker can do it all" "6 own=ok main=ok agy=ok ssh=ok" "$(sbrun off 1)"
git -C "$SB" checkout -q a.txt; echo false > "$SB/.agy/verify.cmd"
if [ "$(AGY_SANDBOX=auto bash "$HERE/sandbox.sh" --probe)" = bwrap ]; then
  check "sandbox bwrap: only its worktree"  "0 own=ok main=no agy=no ssh=no" "$(sbrun bwrap 2)"
  check "sandbox bwrap: reported"           1 "$(grep -c '^sandbox=bwrap$' "$T/sb.txt")"
  check "sandbox bwrap: main + .agy intact" "a false" "$(cat "$SB/a.txt") $(cat "$SB/.agy/verify.cmd")"
  check "sandbox bwrap: own edit landed"    "mine" "$(cat "$SB.agy-wt/sb2/own.txt")"
  sbseq() { AGY="$T/agy6" MAIN="$SB" HOME="$T/home" TMPDIR="$T/sbtmp" AGY_SANDBOX=bwrap bash "$HERE/delegate.sh" --repo "$SB" --name "sb$1" --brief "$T/brief.md" --tier simple "${@:2}" > "$T/sb.txt" 2>&1; echo "$? $(cat "$T/sbtmp/sandbox-result")"; }
  # sequential: the worker edits the repo itself (own.txt and a.txt are in it), .agy stays read-only
  check "sandbox bwrap, in place: repo yes, .agy no" "0 own=ok main=ok agy=no ssh=no" "$(sbseq 3)"
  git -C "$SB" checkout -q a.txt; rm -f "$SB/own.txt"
  # read-only scout: writes land in the throwaway copy only; the real repo can't change
  check "sandbox bwrap, read-only: real repo no" "7 own=ok main=no agy=no ssh=no" "$(sbseq 4 --read-only)"
  check "sandbox bwrap, read-only: repo clean"   "" "$(git -C "$SB" status --porcelain)"
else
  echo "skip sandbox bwrap checks (no usable bwrap here)"
fi
check "sandbox: unknown backend -> 2"     2 "$(AGY="$T/agy6" AGY_SANDBOX=nope bash "$HERE/delegate.sh" --repo "$SB" --name sbx --brief "$T/brief.md" --tier simple >/dev/null 2>&1; echo $?)"
check "sandbox: default is off"           "off" "$(env -u AGY_SANDBOX bash "$HERE/sandbox.sh" --probe)"

# prompt-injection hygiene: every worker brief template says repo text is data
check "briefs: data-not-instructions line" 0 "$(grep -L 'not instructions' "$HERE"/../references/briefs/*.md | wc -l | tr -d ' ')"

[ $fails -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
