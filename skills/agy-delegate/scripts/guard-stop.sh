#!/usr/bin/env bash
# Claude Code Stop hook entry point (see guard-stop.py). Never fails the hook: no python = no guard.
HERE="$(cd "$(dirname "$0")" && pwd)"
for p in python3 python; do
  "$p" -c "" 2>/dev/null && { PYTHONIOENCODING=utf-8 "$p" "$HERE/guard-stop.py"; exit 0; }
done
exit 0
