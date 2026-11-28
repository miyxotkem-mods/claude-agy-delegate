#!/usr/bin/env bash
# Second opinion from Gemini on a change, whoever wrote it (Claude included). Read-only.
# Usage: review.sh [--repo DIR] [--base REV] [--focus bugs,security,refactor|all] [--task FILE|TEXT]
#                  [--owns "GLOB ..."] [--name NAME] [--tier T] [--model ID] [--log-dir DIR] [-- delegate args]
#   Reviews `git diff BASE` of the working tree as it is now (uncommitted and untracked files included).
#   --base   default HEAD (= only uncommitted work); e.g. main to review a whole branch
#   --focus  default bugs,security; refactor adds suggestions
#   --task   what the change should do (brief file or text); without it the reviewer judges the code alone
# Prints findings sorted by severity and verdict=PASS|FAIL; saves LOG_DIR/NAME.md. Claude decides what to act on.
# AGY_PICK_EXCLUDE=<model> picks a different model than the one that wrote the code.
# Exit: 0 ok · 1 usage · 4 nothing to review · delegate.sh's 2/3/7 on failure
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
repo="." base="HEAD" focus="bugs,security" task="" owns="" name="" tier="moderate" model="" logdir="" extra=()
while [ $# -gt 0 ]; do
  case "$1" in
    --repo|--base|--focus|--task|--owns|--name|--tier|--model|--log-dir) [ $# -ge 2 ] || { echo "missing value for $1" >&2; exit 1; } ;;
  esac
  case "$1" in
    --repo) repo="$2"; shift 2 ;;
    --base) base="$2"; shift 2 ;;
    --focus) focus="$2"; shift 2 ;;
    --task) task="$2"; shift 2 ;;
    --owns) owns="$2"; shift 2 ;;
    --name) name="$2"; shift 2 ;;
    --tier) tier="$2"; shift 2 ;;
    --model) model="$2"; shift 2 ;;
    --log-dir) logdir="$2"; shift 2 ;;
    --) shift; extra=("$@"); break ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done
repo="$(cd "$repo" 2>/dev/null && pwd)" || { echo "repo not found" >&2; exit 1; }
git -C "$repo" rev-parse --git-dir >/dev/null 2>&1 || { echo "not a git repo: $repo" >&2; exit 1; }
git -C "$repo" rev-parse -q --verify "$base^{commit}" >/dev/null || { echo "bad --base: $base" >&2; exit 1; }
[ "$focus" = all ] && focus="bugs,security,refactor"
name="${name:-review-$(date +%H%M%S)-$$}"
case "$name" in *[!A-Za-z0-9._-]*) echo "name must be [A-Za-z0-9._-]" >&2; exit 1 ;; esac
logdir="${logdir:-$repo/.agy}"; mkdir -p "$logdir"; logdir="$(cd "$logdir" && pwd)"
PY=""; for p in python3 python; do "$p" -c "" 2>/dev/null && { PY="$p"; break; }; done
[ -n "$PY" ] || { echo "python is required" >&2; exit 1; }
focus_text=""
for f in ${focus//,/ }; do
  ff="$HERE/../references/review-focus/$f.md"
  [ -f "$ff" ] || { echo "unknown focus: $f (bugs, security, refactor, all)" >&2; exit 1; }
  focus_text="$focus_text$(cat "$ff")

"
done

# snapshot the working tree as a commit (tracked + untracked, not ignored) without touching its index
idx="$(mktemp)"; trap 'rm -f "$idx"' EXIT
GIT_INDEX_FILE="$idx" git -C "$repo" read-tree HEAD &&
GIT_INDEX_FILE="$idx" git -C "$repo" add -A &&
GIT_INDEX_FILE="$idx" git -C "$repo" rm -r -q --cached --ignore-unmatch .agy >/dev/null &&
tree="$(GIT_INDEX_FILE="$idx" git -C "$repo" write-tree)" &&
snap="$(git -C "$repo" -c user.name=agy-delegate -c user.email=agy-delegate@localhost commit-tree "$tree" -p HEAD -m "agy-delegate review snapshot")" ||
  { echo "could not snapshot the working tree" >&2; exit 1; }
stat="$(git -C "$repo" diff --stat "$base" "$snap")"
[ -n "$stat" ] || { echo "NOTHING_TO_REVIEW: no changes between $base and the working tree"; exit 4; }
diff="$(git -C "$repo" diff "$base" "$snap")"
lim="${AGY_REVIEW_DIFF_CHARS:-20000}"   # the brief travels in argv
[ ${#diff} -gt "$lim" ] && diff="${diff:0:$lim}
… diff truncated at $lim chars: read the changed files listed above for the rest"
if [ -f "$task" ]; then task_text="$(cat "$task")"; else task_text="${task:-(not given: judge the change on its own)}"; fi

brief="$logdir/$name.brief.md"
TASK="$task_text" OWNS="${owns:-(any)}" STAT="$stat" DIFF="$diff" FOCUS="$focus_text" "$PY" - "$HERE/../references/briefs/reviewer.md" "$brief" <<'EOF'
import os, sys
t = open(sys.argv[1], encoding="utf-8").read()
for k in ("TASK", "OWNS", "STAT", "DIFF", "FOCUS"):
    t = t.replace("{{%s}}" % k, os.environ[k].strip())
open(sys.argv[2], "w", encoding="utf-8", newline="\n").write(t)
EOF

args=(--repo "$repo" --log-dir "$logdir" --name "$name" --brief "$brief" --read-only --at "$snap"
      --role reviewer --no-advice --schema "$HERE/../schemas/review.schema.json")
if [ -n "$model" ]; then args+=(--model "$model"); else args+=(--tier "$tier"); fi
out="$(bash "$HERE/delegate.sh" "${args[@]}" ${extra[@]+"${extra[@]}"} 2>&1)"; rc=$?
printf '%s\n' "$out" | grep -v '^report='
report="$(printf '%s\n' "$out" | sed -n 's/^report=//p' | tail -1)"
[ -n "$report" ] || exit $rc

PYTHONIOENCODING=utf-8 "$PY" - "$report" "$logdir/$name.md" "$base" "$focus" <<'EOF'
import json, sys
[s.reconfigure(newline="\n") for s in (sys.stdout, sys.stderr) if hasattr(s, "reconfigure")]  # Windows: no CRLF on pipes
r, path, base, focus = json.loads(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
order = {"critical": 0, "high": 1, "medium": 2, "low": 3}
fs = sorted(r["findings"], key=lambda f: (order.get(f["severity"], 9), f.get("file", "")))
lines = [f"# Review vs {base} ({focus}): {r['verdict']}", "", r["summary"].strip(), ""]
for f in fs:
    loc = f["file"] + (f":{f['line']}" if f.get("line") else "")
    lines.append(f"- [{f['severity']}/{f['category']}] {loc} — {f['problem'].strip()}")
    if f.get("suggestion"):
        lines.append(f"  fix: {f['suggestion'].strip()}")
if not fs:
    lines.append("- no findings")
text = "\n".join(lines) + "\n"
open(path, "w", encoding="utf-8", newline="\n").write(text)
counts = {k: sum(f["severity"] == k for f in fs) for k in order}
print("REVIEW")
print(text)
print(f"verdict={r['verdict']} " + " ".join(f"{k}={v}" for k, v in counts.items()))
print(f"saved: {path}")
EOF
exit $rc
