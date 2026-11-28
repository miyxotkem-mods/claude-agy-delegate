#!/usr/bin/env bash
# Run one agy round and print a compact, parseable summary.
# Usage: delegate.sh --repo DIR --name NAME --brief FILE --tier scout|trivial|simple|moderate|complex|hard
#                    [--model ID] [--resume CONVERSATION_ID] [--round N]
#                    [--timeout 30m] [--edits-only] [--read-only [--at REV]] [--log-dir DIR] [--no-advice]
#                    [--role worker|reviewer|asker]   (ledger: only worker rounds count in tier stats)
#                    [--worktree] [--include DIR]... [--schema FILE]
# --worktree: run in a separate git worktree REPO.agy-wt/NAME (branch agy/NAME) branched from HEAD, so the
#   worker never touches the files Claude is editing; prints worktree=<path>. Uncommitted changes in REPO are
#   not in that copy. Land it after review: worktree.sh land REPO NAME "message". Fix rounds reuse it.
# --include DIR: extra directory the worker may read (repeatable), e.g. a copy of logs or docs.
# --schema FILE: JSON schema for the structured report instead of schemas/report.schema.json.
# AGY_SANDBOX=auto|bwrap|sandbox-exec runs agy in sandbox.sh: it can write only its working dir (and temp/
#   agy state dirs), Claude's .agy/ and the main checkout are read-only, ~/.ssh & co are hidden. Default off.
# Model: --model wins; else pick-model.sh picks the most fitting (model, effort) for --tier on this plan.
# --read-only: scout/reviewer runs. The worker gets a throwaway worktree of HEAD (or --at REV), so the real
#   checkout cannot change; any change it makes, there or in the real repo, is reported (exit 7).
#   Its report summary is saved as LOG_DIR/map-NAME.md (the scout's map, used by team.sh context packs).
# Ledger: every round is appended to LOG_DIR/ledger.jsonl (see ledger.py). A round > 1 records that the
#   previous round failed review. On round 1, a tier that keeps failing review on this repo starts one tier
#   higher (prints tier=… and a note); --no-advice or --model turns that off.
# Prints base=<sha> (HEAD before the run). Commits the worker makes on the same branch are undone with
#   git reset --soft <base>, so everything it did shows in `git diff <base>` / `git status`.
# Claude's control files (.agy/verify*.cmd, setup.cmd, this brief) are copied before the run and restored
#   if the worker edits or deletes them; a new verify.cmd / verify-NAME.cmd is moved aside.
# Exit: 0 ok · 1 usage · 2 agy failed/timed out · 3 no valid structured report
#       6 worker touched control files (restored) · 7 --read-only run changed files
#       8 worker rewrote history or switched branch (not undone; inspect git reflog)
# Workers at once: AGY_MAX_WORKERS (default 3, 0 = no limit) across all repos on this machine; a run waits
#   for a free slot (AGY_SLOT_WAIT seconds, default 3600). Rate limit / quota errors (AGY_QUOTA_RE) are retried
#   AGY_QUOTA_RETRIES times (default 3) with backoff from AGY_QUOTA_WAIT seconds (default 30), but only if
#   the failed attempt changed nothing; otherwise it prints QUOTA_HIT so the round can be resumed later.
set -uo pipefail

AGY="${AGY:-agy}"                      # override for tests
HERE="$(cd "$(dirname "$0")" && pwd)"
SCHEMA="$HERE/../schemas/report.schema.json"

repo="" name="" brief="" tier="" resume="" round=1 tmo="30m" mode=() model="" logdir="" ro="" at="" advice=1 role=worker
use_wt="" incl=()
while [ $# -gt 0 ]; do
  case "$1" in
    --repo|--name|--brief|--tier|--resume|--round|--timeout|--model|--log-dir|--at|--role|--include|--schema)
      [ $# -ge 2 ] || { echo "missing value for $1" >&2; exit 1; } ;;
  esac
  case "$1" in
    --repo) repo="$2"; shift 2 ;;
    --name) name="$2"; shift 2 ;;
    --brief) brief="$2"; shift 2 ;;
    --tier) tier="$2"; shift 2 ;;
    --resume) resume="$2"; shift 2 ;;
    --round) round="$2"; shift 2 ;;
    --timeout) tmo="$2"; shift 2 ;;
    --edits-only) mode=(--mode accept-edits); shift ;;
    --read-only) ro=1; mode=(--mode accept-edits); shift ;;
    --model) model="$2"; shift 2 ;;
    --log-dir) logdir="$2"; shift 2 ;;
    --at) at="$2"; shift 2 ;;
    --role) role="$2"; shift 2 ;;
    --worktree) use_wt=1; shift ;;
    --include) [ -d "$2" ] || { echo "include dir not found: $2" >&2; exit 1; }; incl+=(--add-dir "$(cd "$2" && pwd)"); shift 2 ;;
    --schema) [ -f "$2" ] || { echo "schema not found: $2" >&2; exit 1; }; SCHEMA="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"; shift 2 ;;
    --no-advice) advice=""; shift ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done

[ -n "$repo" ] && [ -n "$name" ] && [ -n "$brief" ] && { [ -n "$tier" ] || [ -n "$model" ]; } || {
  echo "usage: delegate.sh --repo DIR --name NAME --brief FILE --tier scout|trivial|simple|moderate|complex|hard [--model ID] [--resume ID] [--round N] [--read-only]" >&2; exit 1; }
case "$tier" in ""|scout|trivial|simple|moderate|complex|hard) ;; *) echo "bad tier: $tier" >&2; exit 1 ;; esac
case "$round" in ''|*[!0-9]*) echo "round must be a number" >&2; exit 1 ;; esac
[ -d "$repo" ] || { echo "repo not found: $repo" >&2; exit 1; }
[ -f "$brief" ] || { echo "brief not found: $brief" >&2; exit 1; }
case "$name" in *[!A-Za-z0-9._-]*) echo "name must be [A-Za-z0-9._-]" >&2; exit 1 ;; esac
# absolute paths: agy runs from inside the repo, so relative --add-dir/--brief would resolve wrongly
repo="$(cd "$repo" && pwd)"
brief="$(cd "$(dirname "$brief")" && pwd)/$(basename "$brief")"

[ -n "$at" ] && [ -z "$ro" ] && { echo "--at needs --read-only" >&2; exit 1; }
[ -n "$use_wt" ] && [ -n "$ro" ] && { echo "--worktree is for edits; --read-only already uses a throwaway copy" >&2; exit 1; }
case "$role" in worker|reviewer|asker) ;; *) echo "role must be worker, reviewer or asker" >&2; exit 1 ;; esac
if [ -n "$use_wt" ]; then
  main_repo="$repo"
  wt_out="$(AGY_WT_ALLOW_DIRTY=1 bash "$HERE/worktree.sh" add "$repo" "$name" 2>&1)" || { echo "worktree add failed: $wt_out" >&2; exit 1; }
  repo="$(printf '%s\n' "$wt_out" | tail -1)"
  logdir="${logdir:-$main_repo/.agy}"
  echo "worktree=$repo"
  [ -n "$(git -C "$main_repo" status --porcelain --untracked-files=no 2>/dev/null)" ] &&
    echo "note: uncommitted changes in $main_repo are not in the worker's copy" >&2
fi

PY=""
for p in python3 python; do "$p" -c "" 2>/dev/null && { PY="$p"; break; }; done
[ -n "$PY" ] || { echo "python is required to parse agy output" >&2; exit 1; }

logdir="${logdir:-$repo/.agy}"
mkdir -p "$logdir"
logdir="$(cd "$logdir" && pwd)"
ledger="$logdir/ledger.jsonl"
# a fix round means Claude's review failed the previous one
[ "$round" -gt 1 ] && PYTHONIOENCODING=utf-8 "$PY" "$HERE/ledger.py" verdict "$ledger" "$name" fail --round $((round - 1)) --implied >/dev/null 2>&1
if [ -n "$tier" ] && [ -n "$advice" ] && [ -z "$model" ] && [ "$round" -eq 1 ]; then
  t2="$(PYTHONIOENCODING=utf-8 "$PY" "$HERE/ledger.py" advise "$ledger" "$tier" 2>"$logdir/.advice.$$")" && [ -n "$t2" ] && [ "$t2" != "$tier" ] && {
    echo "advice: $(cat "$logdir/.advice.$$")"; tier="$t2"; }
  rm -f "$logdir/.advice.$$"
fi
[ -n "$tier" ] && echo "tier=$tier"

picked=""
pick() { model="$(AGY="$AGY" bash "$HERE/pick-model.sh" --tier "$tier")" || { echo "AGY_FAILED no model"; exit 2; }; picked=1; }
[ -z "$model" ] && pick
echo "model=$model"

out="$logdir/run-$name-$round.json"
err="$logdir/run-$name-$round.err"

# Snapshot before the run, kept outside the repo:
# - HEAD and branch: worker commits are undone (soft reset) so the change stays reviewable as a diff
# - tree state: --read-only check
# - Claude's control files: .agy/ is gitignored, so edits there never show in the diff; they are restored
snap="$(mktemp -d "${TMPDIR:-/tmp}/agy-delegate.XXXXXX")" || exit 1
rwt=""
slot=""
cleanup() {
  [ -n "$rwt" ] && git -C "$repo" worktree remove --force "$rwt" >/dev/null 2>&1
  [ -n "$slot" ] && [ "$(cat "$slot/pid" 2>/dev/null)" = "$$" ] && rm -rf "$slot"
  rm -rf "$snap"
}
trap cleanup EXIT
is_git=""; git -C "$repo" rev-parse --git-dir >/dev/null 2>&1 && is_git=1
base="" branch0=""
if [ -n "$is_git" ]; then
  base="$(git -C "$repo" rev-parse -q --verify HEAD 2>/dev/null)"
  branch0="$(git -C "$repo" symbolic-ref -q HEAD 2>/dev/null)"
fi
[ -n "$base" ] && echo "base=$base"
tree_state() { [ -n "$is_git" ] && { git -C "$1" status --porcelain --untracked-files=all -- . ':!.agy'; git -C "$1" diff -- . ':!.agy'; } 2>/dev/null | cksum; }
ctl_list() { for d in "$repo/.agy" "$logdir"; do ls "$d"/verify*.cmd "$d"/setup.cmd 2>/dev/null; done | sort -u; }
ctl_list > "$snap/before.list"
{ cat "$snap/before.list"; echo "$brief"; } | sort -u | { i=0; while IFS= read -r f; do
  i=$((i+1)); cp -p "$f" "$snap/f$i" && printf '%s\t%s\n' "$i" "$f"; done; } > "$snap/manifest"
plan=""; for d in "$logdir" "$repo/.agy"; do [ -f "$d/plan.json" ] && { plan="$d/plan.json"; cp -p "$plan" "$snap/plan.json"; break; }; done
tree0="$(tree_state "$repo")"

# --read-only: the worker gets a throwaway detached worktree of HEAD, so it cannot change the real checkout.
workdir="$repo"
ro_rev="${at:-$base}"
if [ -n "$ro" ] && [ -n "$base" ]; then
  rwt="$snap/ro-worktree"
  if git -C "$repo" worktree add -q --detach "$rwt" "$ro_rev" >/dev/null 2>&1; then
    workdir="$rwt"
    [ -n "$(git -C "$repo" status --porcelain --untracked-files=no 2>/dev/null)" ] &&
      echo "note: read-only run sees HEAD; uncommitted changes in $repo are not in its copy" >&2
  else
    rwt=""; echo "note: could not create a read-only worktree, checking for changes after the run instead" >&2
  fi
fi

# worker slots: one directory per slot, created atomically with mkdir; a slot whose owner died is reclaimed
slots_dir="${AGY_DELEGATE_CACHE:-$HOME/.cache/agy-delegate}/slots"
max_workers="${AGY_MAX_WORKERS:-3}"
acquire_slot() {
  case "$max_workers" in ''|*[!0-9]*) max_workers=3 ;; esac
  [ "$max_workers" -eq 0 ] && return 0
  mkdir -p "$slots_dir"
  local t0=$SECONDS said="" i d p
  while :; do
    for i in $(seq 1 "$max_workers"); do
      d="$slots_dir/$i"
      if mkdir "$d" 2>/dev/null; then
        echo $$ > "$d/pid"; slot="$d"
        # for the Stop hook: which repo's .agy this run reports to, and what it is
        { command -v cygpath >/dev/null 2>&1 && cygpath -ml "$logdir" || printf '%s\n' "$logdir"; } > "$d/logdir"   # long name, not 8.3
        printf '%s %s round %s\n' "$role" "$name" "$round" > "$d/what"
        [ -r "/proc/$$/winpid" ] && cat "/proc/$$/winpid" > "$d/winpid" 2>/dev/null   # Git Bash: Windows pid
        return 0
      fi
      p="$(cat "$d/pid" 2>/dev/null)"
      if { [ -n "$p" ] && ! kill -0 "$p" 2>/dev/null; } ||
         { [ -z "$p" ] && [ -n "$(find "$d" -maxdepth 0 -mmin +1 2>/dev/null)" ]; }; then
        # stale: move it away atomically, then put it back if someone else had just claimed it
        if mv "$d" "$d.stale.$$" 2>/dev/null; then
          q="$(cat "$d.stale.$$/pid" 2>/dev/null)"
          if [ -n "$q" ] && [ "$q" != "$p" ] && kill -0 "$q" 2>/dev/null; then mv "$d.stale.$$" "$d" 2>/dev/null
          else rm -rf "$d.stale.$$"; fi
        fi
      fi
    done
    [ -z "$said" ] && { echo "note: $max_workers workers already running, waiting for a free slot" >&2; said=1; }
    [ $((SECONDS - t0)) -ge "${AGY_SLOT_WAIT:-3600}" ] && return 1
    sleep 2
  done
}
acquire_slot || { echo "AGY_FAILED no free worker slot after ${AGY_SLOT_WAIT:-3600}s (AGY_MAX_WORKERS=$max_workers)"; exit 2; }
tree0w="$(tree_state "$workdir")"; head0w="$(git -C "$workdir" rev-parse -q --verify HEAD 2>/dev/null)"

# sandbox: decided once per run; the worker may write its working dir only
sbx=()
sb="$(AGY_SANDBOX="${AGY_SANDBOX:-off}" bash "$HERE/sandbox.sh" --probe)" || { echo "AGY_FAILED sandbox: AGY_SANDBOX=${AGY_SANDBOX:-} unavailable ($sb)"; exit 2; }
if [ "$sb" != off ]; then
  sbx=(bash "$HERE/sandbox.sh" --write "$workdir" --protect "$logdir")
  [ -d "$repo/.agy" ] && sbx+=(--protect "$repo/.agy")
  [ -n "${main_repo:-}" ] && sbx+=(--protect "$main_repo")
  [ "$workdir" != "$repo" ] && sbx+=(--protect "$repo")
  sbx+=(--)
fi
echo "sandbox=$sb"

run_agy() {
  # shortcut: brief goes in argv, Windows caps a command line at ~32k chars; switch to --input-format stream-json if briefs grow that big
  args=(-p "$(cat "$brief")" --model "$model" --output-format json
        --json-schema "$SCHEMA" --print-timeout "$tmo" --add-dir "$workdir" ${incl[@]+"${incl[@]}"} ${mode[@]+"${mode[@]}"})
  [ -n "$resume" ] && args=(-r "$resume" "${args[@]}")
  (cd "$workdir" && ${sbx[@]+"${sbx[@]}"} "$AGY" "${args[@]}") > "$out" 2> "$err"
  rc=$?
}
run_agy

# The plan dropped a model since `agy models` was cached (e.g. a retired family):
# clear the cache, re-pick and retry once. Only for auto-picked models; agy fails this before any work.
# The wording of agy's error can change between versions: AGY_MODEL_ERROR_RE overrides the pattern.
model_re="${AGY_MODEL_ERROR_RE:-not recognized as a known model|unknown model|invalid model|model[^.]*(not found|not available|unsupported|retired)}"
if [ $rc -ne 0 ] && [ -n "$picked" ] && grep -Eiq "$model_re" "$err" "$out" 2>/dev/null; then
  echo "note: $model is no longer on this plan, refreshing the model list" >&2
  rm -f "${AGY_DELEGATE_CACHE:-$HOME/.cache/agy-delegate}"/models*.txt
  pick
  echo "model=$model"
  run_agy
fi

# rate limit / quota: back off and retry, but never re-run a round that already changed files
quota_re="${AGY_QUOTA_RE:-rate.?limit|quota|resource.?exhausted|too many requests|(^|[^0-9])429([^0-9]|$)|overloaded|try again later}"
qtry=0; qmax="${AGY_QUOTA_RETRIES:-3}"; qwait="${AGY_QUOTA_WAIT:-30}"
while [ $rc -ne 0 ] && grep -Eiq "$quota_re" "$err" "$out" 2>/dev/null; do
  if [ "$tree0w" != "$(tree_state "$workdir")" ] || [ "$head0w" != "$(git -C "$workdir" rev-parse -q --verify HEAD 2>/dev/null)" ]; then
    echo "QUOTA_HIT: agy hit a rate limit/quota after changing files; not retrying. Resume later with --resume <conversation_id>"; break
  fi
  if [ $qtry -ge "$qmax" ]; then echo "QUOTA_EXHAUSTED: still rate limited after $qmax retries; wait and run the round again"; break; fi
  w=$(( qwait * (1 << qtry) )); [ "$qwait" -gt 0 ] && w=$(( w + RANDOM % qwait ))
  qtry=$((qtry + 1))
  echo "note: agy hit a rate limit/quota, retry $qtry/$qmax in ${w}s" >&2
  sleep "$w"
  run_agy
done

guard=0
setg() { [ $guard -eq 0 ] && guard=$1; }

# control files: restore edited/deleted ones, quarantine new verify files this worker could use to pass itself
restored=()
while IFS=$'\t' read -r i f; do
  if [ ! -f "$f" ] || ! cmp -s "$snap/f$i" "$f"; then cp -p "$snap/f$i" "$f"; restored+=("$f"); fi
done < "$snap/manifest"
if [ ${#restored[@]} -gt 0 ]; then
  echo "CONTROL_FILES_RESTORED: the worker edited or deleted these; restored from the pre-run copy:"
  printf '    %s\n' "${restored[@]}"; setg 6
fi
while IFS= read -r f; do
  case "$(basename "$f")" in
    verify.cmd|"verify-$name.cmd")
      mv -f "$f" "$f.rejected-$name-$round"
      echo "CONTROL_FILE_REJECTED: $f appeared during the run; moved to $f.rejected-$name-$round"; setg 6 ;;
    *) echo "CONTROL_FILE_NEW: $f appeared during the run; keep it only if you wrote it" ;;
  esac
done < <(ctl_list | comm -13 "$snap/before.list" -)
if [ -n "$plan" ] && ! cmp -s "$snap/plan.json" "$plan" 2>/dev/null; then
  echo "PLAN_CHANGED: $plan changed during the run (fine if you edited it yourself):"
  diff -u "$snap/plan.json" "$plan" 2>/dev/null | tail -n +3 | head -30 | sed 's/^/    /'
fi

# worker commits: undo them with a soft reset (changes kept, staged; commits stay in the reflog)
if [ -n "$base" ] && [ -z "$rwt" ]; then
  head="$(git -C "$repo" rev-parse -q --verify HEAD 2>/dev/null)"
  branch1="$(git -C "$repo" symbolic-ref -q HEAD 2>/dev/null)"
  if [ "$head" != "$base" ]; then
    if [ "$branch1" = "$branch0" ] && git -C "$repo" merge-base --is-ancestor "$base" "$head" 2>/dev/null &&
       git -C "$repo" reset -q --soft "$base"; then
      echo "HEAD_MOVED: worker committed $base..$head; undone with git reset --soft (changes kept staged, commits in reflog)"
    else
      echo "HEAD_MOVED: worker rewrote history or switched branch (${branch0:-detached} -> ${branch1:-detached} at $head); nothing undone, inspect git reflog"
      setg 8
    fi
  fi
fi

if [ -n "$ro" ] && [ -n "$is_git" ]; then
  changed=""
  [ "$tree0" != "$(tree_state "$repo")" ] && changed="$repo"
  [ -n "$base" ] && [ "$(git -C "$repo" rev-parse -q --verify HEAD)" != "$base" ] && changed="$repo"
  [ -n "$rwt" ] && { [ -n "$(git -C "$rwt" status --porcelain --untracked-files=all 2>/dev/null)" ] ||
                     [ "$(git -C "$rwt" rev-parse HEAD 2>/dev/null)" != "$(git -C "$repo" rev-parse "$ro_rev^{commit}" 2>/dev/null)" ]; } && changed="${changed:-$rwt}"
  if [ -n "$changed" ]; then
    echo "READ_ONLY_VIOLATION: the run changed files in $changed:"
    git -C "$changed" status --porcelain -- . ':!.agy' | head -20 | sed 's/^/    /'
    [ "$changed" = "$rwt" ] && echo "    (only in the throwaway copy; the real checkout is untouched)"
    setg 7
  fi
fi

# the worker may cite throwaway-copy paths in any spelling (/tmp/…, C:/…, C:\…): map them all to the repo
# Passed in a file: Git Bash rewrites /… values of env vars and arguments for native programs like python.
pathmap="$snap/pathmap"
{ printf '%s\n' "$repo"
  if [ -n "$rwt" ]; then
    printf '%s\n' "$rwt"
    if command -v cygpath >/dev/null 2>&1; then
      for o in -m -w -ml -wl; do cygpath $o "$rwt"; done   # C:/…, C:\…, and long names (not 8.3) of both
    fi
  fi; } > "$pathmap"
# Windows consoles default to cp1252; reports often contain non-ASCII (e.g. Vietnamese)
PATHMAP="$pathmap" PYTHONIOENCODING=utf-8 "$PY" - "$out" "$rc" "$err" "$SCHEMA" "$guard" "$rwt" "$repo" \
  "$HERE" "$ledger" "$name" "$round" "$tier" "$model" "$ro" "$logdir" "$role" <<'EOF'
import json, os, sys
[s.reconfigure(newline="\n") for s in (sys.stdout, sys.stderr) if hasattr(s, "reconfigure")]  # Windows: no CRLF on pipes
out, rc, err, schema_path, guard = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4], int(sys.argv[5])
rwt, repo, here, ledger_path, name, rnd, tier, model, ro, logdir, role = sys.argv[6:17]
sys.path.insert(0, here)
import ledger
row = dict(type="round", name=name, round=int(rnd), tier=tier, model=model, role=role, seconds=0, tokens=0, report_status=None)
def done(code):
    try:
        ledger.append(ledger_path, dict(row, exit=code))
    except OSError as e:
        print(f"note: ledger not written: {e}", file=sys.stderr)
    sys.exit(code)
def tail(path):
    try: return open(path, encoding="utf-8", errors="replace").read()[-1500:]
    except OSError: return ""
try:
    d = json.load(open(out, encoding="utf-8"))
    if not isinstance(d, dict): raise ValueError("not an object")
except Exception:
    print(f"AGY_FAILED exit={rc} output_not_json\n{tail(err)}")
    done(2)
s = d.get("structured_output")
u = d.get("usage") or {}
secs = d.get("duration_seconds") or 0
print(f"conversation_id={d.get('conversation_id') or ''}")
if isinstance(secs, (int, float)): row["seconds"] = round(secs)
if isinstance(u, dict) and isinstance(u.get("total_tokens"), int): row["tokens"] = u["total_tokens"]
print(f"agy_status={d.get('status') or ''} turns={d.get('num_turns') or ''} seconds={round(secs) if isinstance(secs, (int, float)) else ''} tokens={u.get('total_tokens', '') if isinstance(u, dict) else ''}")
if rc != 0 or d.get("status") != "SUCCESS":
    print(f"AGY_FAILED exit={rc}")
    print(str(d.get("response") or "")[-1500:] or tail(err))
    done(2)

# minimal validation against report.schema.json: required keys, types, enums
schema = json.load(open(schema_path, encoding="utf-8"))
T = {"string": str, "array": list, "object": dict}
def problems(v, sc, path="report"):
    t = sc.get("type")
    if t and not isinstance(v, T[t]): return [f"{path} is not {t}"]
    if "enum" in sc and v not in sc["enum"]: return [f"{path}={v!r} not in {sc['enum']}"]
    p = []
    if t == "object":
        p += [f"{path}.{k} missing" for k in sc.get("required", []) if k not in v]
        for k, sub in sc.get("properties", {}).items():
            if k in v: p += problems(v[k], sub, f"{path}.{k}")
    if t == "array" and "items" in sc:
        for i, x in enumerate(v): p += problems(x, sc["items"], f"{path}[{i}]")
    return p
bad = problems(s, schema) if s is not None else ["structured_output missing"]
if bad:
    print("NO_STRUCTURED_REPORT " + "; ".join(bad[:5]))
    print(str(d.get("response") or "")[-1500:])
    done(3)
rep = json.dumps(s, ensure_ascii=False)
pm = open(os.environ["PATHMAP"], encoding="utf-8").read().splitlines()
repo_as_given, alts = pm[0], {a for a in pm[1:] if a}
for alt in sorted(alts, key=len, reverse=True):  # paths in the throwaway copy -> real repo, as the caller spelled it
    rep = rep.replace(json.dumps(alt)[1:-1], json.dumps(repo_as_given)[1:-1])
print("report=" + rep)
row["report_status"] = s.get("status") or s.get("verdict") or s.get("confidence")
if ro and role == "worker" and s.get("summary"):  # scout map, for team.sh context packs
    with open(os.path.join(logdir, f"map-{name}.md"), "w", encoding="utf-8", newline="\n") as f:
        f.write(json.loads(rep)["summary"].rstrip() + "\n")
done(guard)
EOF
