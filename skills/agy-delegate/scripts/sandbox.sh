#!/usr/bin/env bash
# Run a command (agy) so it can write only where it should and cannot read credentials.
# Usage: sandbox.sh [--write DIR]... [--protect PATH]... -- CMD [ARGS...]
#        sandbox.sh --probe              prints the backend that would be used (or "off")
# Inside the sandbox the whole filesystem is read-only except:
#   --write DIRs (the worker's checkout), the temp dir, and agy's state dirs (AGY_SANDBOX_RW,
#   ':'-separated; default: ~/.gemini ~/.antigravity ~/.config ~/.cache ~/.local/state, those that exist).
# --protect PATHs stay read-only even inside a writable dir (Claude's .agy/, the main checkout).
# AGY_SANDBOX_HIDE (':'-separated) is made invisible; default: ~/.ssh ~/.aws ~/.gnupg ~/.config/gh
#   ~/.docker ~/.kube ~/.azure ~/.netrc ~/.git-credentials ~/.npmrc ~/.pypirc.
# Network stays on (agy needs it).
# Backend, from AGY_SANDBOX: off (default) · auto · bwrap (Linux) · sandbox-exec (macOS, experimental).
#   auto picks what this OS has; with none (e.g. Windows) it prints a note and runs unsandboxed.
# Exit: the command's exit code · 1 usage / requested backend unavailable
set -uo pipefail

mode="${AGY_SANDBOX:-off}"
backend() {
  case "$mode" in
    off) echo off ;;
    bwrap) command -v bwrap >/dev/null 2>&1 && echo bwrap || echo missing ;;
    sandbox-exec) command -v sandbox-exec >/dev/null 2>&1 && echo sandbox-exec || echo missing ;;
    auto)
      if command -v bwrap >/dev/null 2>&1 && bwrap --ro-bind / / --dev /dev true 2>/dev/null; then echo bwrap
      elif command -v sandbox-exec >/dev/null 2>&1; then echo sandbox-exec
      else echo none; fi ;;
    *) echo bad ;;
  esac
}
b="$(backend)"
if [ "${1:-}" = --probe ]; then
  case "$b" in missing|bad) echo "$b"; exit 1 ;; none) echo off ;; *) echo "$b" ;; esac
  exit 0
fi

writes=() protects=()
while [ $# -gt 0 ]; do
  case "$1" in
    --write) writes+=("$2"); shift 2 ;;
    --protect) protects+=("$2"); shift 2 ;;
    --) shift; break ;;
    *) echo "sandbox.sh: unknown arg $1" >&2; exit 1 ;;
  esac
done
[ $# -gt 0 ] || { echo "usage: sandbox.sh [--write DIR]... [--protect PATH]... -- CMD [ARGS...]" >&2; exit 1; }

case "$b" in
  off) exec "$@" ;;
  none) echo "note: AGY_SANDBOX=auto but this OS has no supported sandbox (bwrap / sandbox-exec); running unsandboxed" >&2; exec "$@" ;;
  missing) echo "sandbox.sh: AGY_SANDBOX=$mode is not available here" >&2; exit 1 ;;
  bad) echo "sandbox.sh: AGY_SANDBOX must be off, auto, bwrap or sandbox-exec (got $mode)" >&2; exit 1 ;;
esac

H="${HOME:-/nonexistent}"
IFS=: read -r -a rw <<< "${AGY_SANDBOX_RW:-$H/.gemini:$H/.antigravity:$H/.config:$H/.cache:$H/.local/state}"
IFS=: read -r -a hide <<< "${AGY_SANDBOX_HIDE:-$H/.ssh:$H/.aws:$H/.gnupg:$H/.config/gh:$H/.docker:$H/.kube:$H/.azure:$H/.netrc:$H/.git-credentials:$H/.npmrc:$H/.pypirc}"
tmp="${TMPDIR:-/tmp}"
real() { (cd "$1" 2>/dev/null && pwd -P) || printf '%s\n' "$1"; }

if [ "$b" = bwrap ]; then
  a=(--ro-bind / / --dev /dev --proc /proc --die-with-parent --bind "$tmp" "$tmp")
  for d in ${rw[@]+"${rw[@]}"} ${writes[@]+"${writes[@]}"}; do [ -d "$d" ] && a+=(--bind "$d" "$d"); done
  for p in ${protects[@]+"${protects[@]}"}; do [ -e "$p" ] && a+=(--ro-bind "$p" "$p"); done
  for h in ${hide[@]+"${hide[@]}"}; do
    if [ -d "$h" ]; then a+=(--tmpfs "$h"); elif [ -e "$h" ]; then a+=(--ro-bind /dev/null "$h"); fi
  done
  exec bwrap "${a[@]}" -- "$@"
fi

# sandbox-exec (macOS): SBPL profile, the last matching rule wins. Experimental: not yet run on a Mac.
q() { printf '"%s"' "$(real "$1" | sed 's/[\\"]/\\&/g')"; }
prof="(version 1)
(allow default)
(deny file-write*)
(allow file-write* (subpath \"/private/tmp\") (subpath \"/private/var/folders\") $(q "$tmp")
  (literal \"/dev/null\") (literal \"/dev/zero\") (literal \"/dev/dtracehelper\") (regex #\"^/dev/tty\") (regex #\"^/dev/fd/\"))"
for d in ${rw[@]+"${rw[@]}"} ${writes[@]+"${writes[@]}"}; do [ -d "$d" ] && prof="$prof
(allow file-write* (subpath $(q "$d")))"; done
for p in ${protects[@]+"${protects[@]}"}; do [ -e "$p" ] && prof="$prof
(deny file-write* (subpath $(q "$p")))"; done
for h in ${hide[@]+"${hide[@]}"}; do [ -e "$h" ] && prof="$prof
(deny file-read* file-write* (subpath $(q "$h")))"; done
exec sandbox-exec -p "$prof" "$@"
