#!/usr/bin/env bash
# Rounds logged in REPO/.agy/ledger.jsonl: tokens and time per tier, model and role. See ledger.py.
#   ledger.sh stats REPO
HERE="$(cd "$(dirname "$0")" && pwd)"
[ "${1:-}" = stats ] && [ -n "${2:-}" ] || { sed -n '2,3p' "$0" >&2; exit 1; }
for p in python3 python; do
  "$p" -c "" 2>/dev/null && PYTHONIOENCODING=utf-8 exec "$p" "$HERE/ledger.py" stats "$2/.agy/ledger.jsonl"
done
echo "python is required" >&2; exit 1
