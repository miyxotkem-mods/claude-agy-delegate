#!/usr/bin/env bash
# Have Gemini read a lot (the whole codebase, long logs, big docs) and answer one question, read-only.
# Saves Claude's own context: Claude reads the answer and the evidence, not the material.
# Usage: ask.sh --question "..." [--repo DIR] [--include PATH]... [--name NAME] [--tier T] [--model ID]
#               [--log-dir DIR] [-- extra delegate.sh args]
#   --repo     codebase Gemini may read (default: current directory)
#   --include  file or directory outside the repo (logs, docs, exports). It is copied to a scratch dir
#              first, so the worker cannot change the original. Paths inside the repo are just referenced.
#              Total size limit: AGY_ASK_MAX_MB (default 500).
#   --tier     default scout (cheapest read-only pair); raise it for questions that need reasoning.
# Prints the answer, confidence, evidence (source + location) and gaps; saves them to LOG_DIR/ask-NAME.md.
# Exit: delegate.sh's exit code (0 ok · 2 agy failed · 3 no valid answer · 7 the worker tried to edit).
set -uo pipefail
# Git Bash on Windows: print C:/… paths, which native tools (python, git, agy) and bash all understand
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s\n' "$1"; fi; }
HERE="$(cd "$(dirname "$0")" && pwd)"
repo="." q="" name="" tier="scout" model="" logdir="" incl=() extra=()
while [ $# -gt 0 ]; do
  case "$1" in
    --repo|--question|--include|--name|--tier|--model|--log-dir) [ $# -ge 2 ] || { echo "missing value for $1" >&2; exit 1; } ;;
  esac
  case "$1" in
    --repo) repo="$2"; shift 2 ;;
    --question) q="$2"; shift 2 ;;
    --include) incl+=("$2"); shift 2 ;;
    --name) name="$2"; shift 2 ;;
    --tier) tier="$2"; shift 2 ;;
    --model) model="$2"; shift 2 ;;
    --log-dir) logdir="$2"; shift 2 ;;
    --) shift; extra=("$@"); break ;;
    *) echo "unknown arg: $1" >&2; exit 1 ;;
  esac
done
[ -n "$q" ] || { sed -n '4,11p' "$0" >&2; exit 1; }
[ -d "$repo" ] || { echo "repo not found: $repo" >&2; exit 1; }
repo="$(cd "$repo" && pwd)"
name="${name:-ask-$(date +%H%M%S)-$$}"
case "$name" in *[!A-Za-z0-9._-]*) echo "name must be [A-Za-z0-9._-]" >&2; exit 1 ;; esac
logdir="${logdir:-$repo/.agy}"; mkdir -p "$logdir"; logdir="$(cd "$logdir" && pwd)"
PY=""; for p in python3 python; do "$p" -c "" 2>/dev/null && { PY="$p"; break; }; done
[ -n "$PY" ] || { echo "python is required" >&2; exit 1; }

# stage outside material as a copy; keep a map copy -> original for the answer
stage="$logdir/.ask-$name"; rm -rf "$stage"; mkdir -p "$stage"
trap 'rm -rf "$stage" "$stage.map"' EXIT
sources="" maplines="" i=0 kb=0
for src in ${incl[@]+"${incl[@]}"}; do
  [ -e "$src" ] || { echo "include not found: $src" >&2; exit 1; }
  abs="$(cd "$(dirname "$src")" && pwd)/$(basename "$src")"
  case "$abs/" in
    "$repo"/*) sources="$sources
- ${abs#"$repo"/} (in the repo)"; continue ;;
  esac
  kb=$((kb + $(du -sk "$abs" | cut -f1)))
  [ "$kb" -le $(( ${AGY_ASK_MAX_MB:-500} * 1024 )) ] || { echo "includes exceed ${AGY_ASK_MAX_MB:-500} MB; narrow them or raise AGY_ASK_MAX_MB" >&2; exit 1; }
  i=$((i + 1)); dst="$stage/$i-$(basename "$abs")"
  cp -R "$abs" "$dst" || { echo "could not copy $abs" >&2; exit 1; }
  sources="$sources
- $(native "$dst")  (copy of $(native "$abs"); cite it as $(native "$abs"))"
  maplines="$maplines$dst	$abs
"
  if command -v cygpath >/dev/null 2>&1; then   # Windows: C:/…, C:\…, and long names (not 8.3) of both
    for o in -m -w -ml -wl; do maplines="$maplines$(cygpath $o "$dst")	$abs
"; done
  fi
done
[ -n "$sources" ] || sources="
- (no extra material: the repo only)"

brief="$logdir/$name.brief.md"
QUESTION="$q" SOURCES="$sources" REPO="$repo" "$PY" - "$HERE/../references/briefs/digest.md" "$brief" <<'EOF'
import os, sys
t = open(sys.argv[1], encoding="utf-8").read()
for k in ("QUESTION", "SOURCES", "REPO"):
    t = t.replace("{{%s}}" % k, os.environ[k].strip())
open(sys.argv[2], "w", encoding="utf-8", newline="\n").write(t)
EOF

args=(--repo "$repo" --log-dir "$logdir" --name "$name" --brief "$brief" --read-only --role asker --no-advice
      --schema "$HERE/../schemas/answer.schema.json")
[ "$i" -gt 0 ] && args+=(--include "$stage")
if [ -n "$model" ]; then args+=(--model "$model"); else args+=(--tier "$tier"); fi
out="$(bash "$HERE/delegate.sh" "${args[@]}" ${extra[@]+"${extra[@]}"} 2>&1)"; rc=$?
printf '%s\n' "$out" | grep -v '^report='
report="$(printf '%s\n' "$out" | sed -n 's/^report=//p' | tail -1)"
[ -n "$report" ] || exit $rc

# via a file: Git Bash rewrites /… env values and arguments for native programs
printf '%s' "$maplines" > "$stage.map"
MAPFILE="$stage.map" PYTHONIOENCODING=utf-8 "$PY" - "$report" "$logdir/$name.md" "$q" <<'EOF'
import json, os, sys
[s.reconfigure(newline="\n") for s in (sys.stdout, sys.stderr) if hasattr(s, "reconfigure")]  # Windows: no CRLF on pipes
r, path, q = json.loads(sys.argv[1]), sys.argv[2], sys.argv[3]
pairs = [l.split("\t") for l in open(os.environ["MAPFILE"], encoding="utf-8").read().splitlines() if "\t" in l]
pairs.sort(key=lambda p: len(p[0]), reverse=True)  # longest spelling first
def orig(s):
    for dst, src in pairs:
        s = s.replace(dst, src)
    return s
lines = [f"# Q: {q}", "", f"**Confidence: {r['confidence']}**", "", orig(r["answer"]).strip(), "", "## Evidence"]
lines += [f"- {orig(e['source'])} @ {e.get('location', '')}" + (f" — \"{e['quote'][:200]}\"" if e.get("quote") else "")
          for e in r["evidence"]] or ["- (none given: treat the answer as unverified)"]
if r["gaps"]:
    lines += ["", "## Gaps (what it could not find or check)"] + [f"- {orig(g)}" for g in r["gaps"]]
text = "\n".join(lines) + "\n"
open(path, "w", encoding="utf-8", newline="\n").write(text)
print("ANSWER")
print(text)
print(f"saved: {path}")
EOF
exit $rc
