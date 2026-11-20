#!/bin/sh
set -u

z=$(ps -o stat 2>/dev/null | awk '/^Z/ { n++ } END { print n + 0 }')
p=$(ps -e 2>/dev/null | awk 'END { print NR + 0 }')
[ "$p" -gt 0 ] || p=1
pct=$((z * 100 / p))

echo "zombies=$z procs=$p (${pct}%)"

if [ "$z" -gt 200 ] || [ "$pct" -gt 20 ]; then
  echo "WARN: zombie process count is high" >&2
  exit 1
fi
