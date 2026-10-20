#!/usr/bin/env bash
# Download + extract pkgconf into its own NEW EMPTY dir (untrusted-data rule),
# then show what its bootstrap makefile actually wants.
set -euo pipefail

ROOT="${ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)}"   # <repo>/third_party
SRC="$ROOT/src"
VER="2.3.0"
D="$SRC/pkgconf-$VER"
URL="https://github.com/pkgconf/pkgconf/archive/refs/tags/pkgconf-$VER.tar.gz"

mkdir -p "$SRC"
if [ -d "$D" ] && [ -n "$(ls -A "$D" 2>/dev/null)" ]; then
  echo "already populated: $D"
else
  mkdir -p "$D"
  echo "downloading into fresh dir: $D"
  curl -sSL --max-time 180 -o "$SRC/pkgconf.tar.gz" "$URL"
  tar xzf "$SRC/pkgconf.tar.gz" -C "$D" --strip-components=1
fi

echo
echo "=== contents ==="
ls "$D" | head -30

echo
echo "=== Makefile.lite ==="
cat "$D/Makefile.lite"
