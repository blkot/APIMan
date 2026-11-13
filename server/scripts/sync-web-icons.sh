#!/usr/bin/env bash
# Copy the macOS provider PNGs into the web client's embedded icon directory.
set -euo pipefail
cd "$(dirname "$0")/.."

SRC="../macos/Sources/APIMan/Icons"
DST="web/icons"

mkdir -p "$DST"
find "$SRC" -maxdepth 1 -type f -name '*.png' -exec cp -p {} "$DST/" \;
echo "synced $(find "$DST" -maxdepth 1 -type f -name '*.png' | wc -l | tr -d ' ') icons into $DST"
