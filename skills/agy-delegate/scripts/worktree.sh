#!/usr/bin/env bash
# One git worktree + branch per parallel phase, so Gemini workers never write over each other.
# Usage:
#   worktree.sh add    REPO PHASE    → prints the worktree path (branch agy/PHASE from REPO's HEAD;
#                                      if it already exists, e.g. after an interruption, prints it again)
#   worktree.sh commit REPO PHASE MSG → commits everything in the phase worktree (after Claude's review)
#   worktree.sh merge  REPO PHASE [--into BRANCH] → merges agy/PHASE into REPO's current branch (--no-ff);
#                                      --into refuses if the current branch is not BRANCH
#   worktree.sh land   REPO PHASE MSG → commit (if needed) + merge + remove: lands a reviewed --worktree run
#   worktree.sh remove REPO PHASE [--force]   (--force also drops an unmerged branch)
#   worktree.sh list   REPO
# Worktrees live beside the repo in REPO.agy-wt/PHASE, outside the repo so test runners don't pick them up.
# If REPO/.agy/setup.cmd exists, `add` runs each line in the new worktree (e.g. `pnpm install`);
# output goes to REPO/.agy/setup-PHASE.log.
# Exit: 0 ok · 1 usage/git error · 5 merge conflict (merge aborted, conflicting files printed)
set -uo pipefail
# Git Bash on Windows: print C:/… paths, which native tools (python, git, agy) and bash all understand
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s\n' "$1"; fi; }

cmd="${1:-}" repo="${2:-}" phase="${3:-}"
[ -n "$cmd" ] && [ -n "$repo" ] || { sed -n '3,12p' "$0" >&2; exit 1; }
repo="$(cd "$repo" && pwd)" || exit 1
git -C "$repo" rev-parse --git-dir >/dev/null 2>&1 || { echo "not a git repo: $repo" >&2; exit 1; }
need_phase() {
  [ -n "$phase" ] || { echo "PHASE required" >&2; exit 1; }
  case "$phase" in *[!A-Za-z0-9._-]*) echo "phase must be [A-Za-z0-9._-]" >&2; exit 1 ;; esac
}
wt="$repo.agy-wt/$phase"
br="agy/$phase"

case "$cmd" in
  add)
    need_phase
    if [ -d "$wt" ] && [ "$(git -C "$wt" rev-parse --abbrev-ref HEAD 2>/dev/null)" = "$br" ]; then
      echo "note: $wt already exists on $br, reusing it" >&2; native "$wt"; exit 0
    fi
    [ -n "${AGY_WT_ALLOW_DIRTY:-}" ] || [ -z "$(git -C "$repo" status --porcelain --untracked-files=no)" ] || {
      echo "commit or stash changes in $repo first; workers branch from HEAD" >&2; exit 1; }
    if git -C "$repo" rev-parse -q --verify "refs/heads/$br" >/dev/null; then
      git -C "$repo" worktree prune
      git -C "$repo" worktree add -q "$wt" "$br" || exit 1   # branch left from an earlier run: keep its work
      echo "note: reattached existing branch $br" >&2
    else
      git -C "$repo" worktree add -q -b "$br" "$wt" HEAD || exit 1
    fi
    if [ -f "$repo/.agy/setup.cmd" ]; then
      slog="$repo/.agy/setup-$phase.log"; : > "$slog"
      while IFS= read -r line || [ -n "$line" ]; do
        line="${line%$'\r'}"
        [ -n "$line" ] && [ "${line#\#}" = "$line" ] || continue
        echo "\$ $line" >> "$slog"
        (cd "$wt" && bash -c "$line") >> "$slog" 2>&1 </dev/null || {
          echo "setup failed in $wt: $line (log: $slog)" >&2; tail -n 20 "$slog" | sed 's/^/    /' >&2; exit 1; }
      done < "$repo/.agy/setup.cmd"
    fi
    native "$wt"
    ;;
  commit)
    need_phase
    msg="${4:?commit message required}"
    git -C "$wt" add -A && git -C "$wt" commit -q -m "$msg" || { echo "nothing to commit in $wt" >&2; exit 1; }
    echo "COMMITTED $br $(git -C "$wt" rev-parse --short HEAD)"
    ;;
  merge)
    need_phase
    if [ "${4:-}" = "--into" ]; then
      cur="$(git -C "$repo" rev-parse --abbrev-ref HEAD)"
      [ "$cur" = "${5:?--into needs a branch}" ] || { echo "$repo is on '$cur', not '$5'; check out $5 first" >&2; exit 1; }
    fi
    git -C "$repo" rev-parse -q --verify "refs/heads/$br" >/dev/null || { echo "no branch $br" >&2; exit 1; }
    [ -z "$(git -C "$wt" status --porcelain --untracked-files=normal 2>/dev/null)" ] || {
      echo "worker left uncommitted changes in $wt; commit them on $br first" >&2; exit 1; }
    [ -z "$(git -C "$repo" status --porcelain --untracked-files=no)" ] || {
      echo "uncommitted changes in $repo; commit or stash them before merging $br" >&2; exit 1; }
    if mout="$(git -C "$repo" merge --no-ff -q -m "Merge phase $phase" "$br" 2>&1)"; then
      echo "MERGED $br into $(git -C "$repo" rev-parse --abbrev-ref HEAD)"
    elif git -C "$repo" rev-parse -q --verify MERGE_HEAD >/dev/null; then
      echo "CONFLICT $br"
      git -C "$repo" diff --name-only --diff-filter=U | sed 's/^/    /'
      git -C "$repo" merge --abort
      exit 5
    else
      echo "merge of $br failed before starting:" >&2
      printf '%s\n' "$mout" | head -5 | sed 's/^/    /' >&2
      exit 1
    fi
    ;;
  land)
    need_phase
    msg="${4:?commit message required}"
    [ -d "$wt" ] || { echo "no worktree $wt" >&2; exit 1; }
    if [ -n "$(git -C "$wt" status --porcelain --untracked-files=normal)" ]; then
      git -C "$wt" add -A && git -C "$wt" commit -q -m "$msg" || { echo "commit failed in $wt" >&2; exit 1; }
    fi
    [ -n "$(git -C "$repo" status --porcelain --untracked-files=no)" ] && {
      echo "uncommitted changes in $repo: commit them, or git stash; worktree.sh land …; git stash pop" >&2; exit 1; }
    bash "$0" merge "$repo" "$phase" || exit $?
    bash "$0" remove "$repo" "$phase" >/dev/null && echo "LANDED $br"
    ;;
  remove)
    need_phase
    if [ "${4:-}" = "--force" ]; then
      git -C "$repo" worktree remove --force "$wt" 2>/dev/null || true
      git -C "$repo" branch -q -D "$br"
    else
      git -C "$repo" merge-base --is-ancestor "$br" HEAD || { echo "$br is not merged; use --force to drop it" >&2; exit 1; }
      if ! git -C "$repo" worktree remove "$wt" 2>/dev/null; then
        [ -z "$(git -C "$wt" status --porcelain --untracked-files=normal 2>/dev/null)" ] || {
          echo "$wt has uncommitted changes; use --force to discard" >&2; exit 1; }
        # clean and merged: only ignored build output is left. Windows git cannot delete some of it
        # ("Function not implemented", e.g. files a WSL build made); plain rm usually can.
        rm -rf "$wt" 2>/dev/null; git -C "$repo" worktree prune
        [ -d "$wt" ] && { echo "note: could not delete $wt (build files another tool made?); delete it by hand, then: git -C \"$repo\" worktree prune && git -C \"$repo\" branch -d $br" >&2; echo "REMOVED_BUT_DIR_LEFT $br"; exit 0; }
      fi
      git -C "$repo" branch -q -d "$br"
    fi
    echo "REMOVED $br"
    ;;
  list)
    git -C "$repo" worktree list | grep -F ".agy-wt/" || echo "no phase worktrees"
    ;;
  *) echo "unknown command: $cmd" >&2; exit 1 ;;
esac
