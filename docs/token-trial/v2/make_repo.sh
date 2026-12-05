#!/usr/bin/env bash
# Build the starting repo of a scenario.  usage: make_repo.sh <scenario> <dest>
S="$(cd "$(dirname "$0")" && pwd)"; sc=$1; d=$2
g() { git -C "$d" -c core.autocrlf=false -c user.name=t -c user.email=t@t "$@" >/dev/null; }
if [ "$sc" = s3 ]; then
  mkdir -p "$d"; cp -r "$S/../../../skills" "$d/skills"
else
  cp -r "$S/fixtures/shop" "$d"
fi
find "$d" -name __pycache__ -prune -exec rm -rf {} + 2>/dev/null
git init -q "$d"; git -C "$d" config core.autocrlf false; g add -A; g commit -qm init
case "$sc" in
  s2) sed -i 's/if qty >= BULK_QTY/if qty > BULK_QTY/' "$d/shop/pricing.py"; g commit -qam "bulk" ;;
  s4) cp "$S/fixtures/report.py" "$d/shop/report.py" ;;   # left uncommitted: the change to review
esac
