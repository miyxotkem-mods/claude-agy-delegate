#!/usr/bin/env bash
# Parallel-mode bookkeeping over <repo>/.agy/plan.json. See team.py for commands; `bash team.sh` lists them.
HERE="$(cd "$(dirname "$0")" && pwd)"
for p in python3 python; do "$p" -c "" 2>/dev/null && PYTHONIOENCODING=utf-8 exec "$p" "$HERE/team.py" "$@"; done
echo "python is required" >&2; exit 1
