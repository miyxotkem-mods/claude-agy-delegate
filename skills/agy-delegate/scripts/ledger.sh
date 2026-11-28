#!/usr/bin/env bash
# Ledger of rounds and review verdicts in REPO/.agy/ledger.jsonl. See ledger.py; `bash ledger.sh` lists commands.
#   ledger.sh verdict REPO NAME pass|fail [--round N]
#   ledger.sh stats   REPO
#   ledger.sh advise  REPO TIER
HERE="$(cd "$(dirname "$0")" && pwd)"
cmd="${1:-}" repo="${2:-}"
[ -n "$cmd" ] && [ -n "$repo" ] || { sed -n '2,5p' "$0" >&2; exit 1; }
shift 2
for p in python3 python; do
  "$p" -c "" 2>/dev/null && PYTHONIOENCODING=utf-8 exec "$p" "$HERE/ledger.py" "$cmd" "$repo/.agy/ledger.jsonl" "$@"
done
echo "python is required" >&2; exit 1
