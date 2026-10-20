#!/usr/bin/env bash
# Build pkgconf-lite as a HOST tool (x86_64 Linux, runs in WSL). No cross-compile here.
# Makefile.lite was read in full before running it (it lives in the extracted archive).
# It declares "no cross-compile support" — worked around by baking OUR prebuilt
# pkgconfig dir in as the default search path, so PKG_CONFIG_PATH need not be set.
set -euo pipefail

ROOT="${ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)}"   # <repo>/third_party
D="$ROOT/src/pkgconf-2.3.0"
OUT="$ROOT/tools/bin"
PRE="$ROOT/prebuilt/arm64-v8a"
# NB: pkgconf is a HOST tool built ONCE, so it can only bake ONE default search path,
# and it is arm64-v8a's.  That is harmless only because every build script sources
# paths.sh, which exports PKG_CONFIG_PATH (and the two PKG_CONFIG_SYSTEM_* filters)
# per ABI — the env vars override the baked defaults.  Run pkgconf WITHOUT paths.sh on
# an x86_64 build and it will quietly answer with arm64 paths.

CC="${CC:-gcc}"

mkdir -p "$OUT"

echo "=== building pkgconf-lite ==="
# Makefile.lite generates config.h with HAVE_STRLCPY/HAVE_STRLCAT/HAVE_STRNDUP,
# but bsdstubs.c guards its bundled implementations with HAVE_DECL_* — the Makefile
# is missing the DECL_. So the guard is always true and it compiles its own
# static-inline strlcpy, which collides with glibc 2.38+'s real one.
# Fix from the command line; the downloaded source stays untouched.
# (STATIC is the Makefile's own pass-through slot, used on both compile and link.)
DECLS="-DHAVE_DECL_STRLCPY=1 -DHAVE_DECL_STRLCAT=1 -DHAVE_DECL_STRNDUP=1"
make -C "$D" -f Makefile.lite clean >/dev/null 2>&1 || true
make -C "$D" -f Makefile.lite \
  CC="$CC" \
  STATIC="$DECLS" \
  SYSTEM_LIBDIR="$PRE/lib/pkgconfig" \
  SYSTEM_INCLUDEDIR="$PRE/include" \
  PKG_DEFAULT_PATH="$PRE/lib/pkgconfig" \
  -j"$(nproc)" 2>&1 | tail -25

echo
echo "=== install ==="
cp "$D/pkgconf-lite" "$OUT/pkg-config"
ls -l "$OUT"

echo
echo "=== smoke test ==="
"$OUT/pkg-config" --version
echo "-- against a known host .pc (if any) --"
ls /usr/lib/x86_64-linux-gnu/pkgconfig/*.pc 2>/dev/null | sed -n 1p | while read -r p; do
  n="$(basename "$p" .pc)"
  echo "probing $n ..."
  # `|| true` is load-bearing: a "not found" answer is a LEGITIMATE result here, and
  # under set -euo pipefail the pipeline inherits pkgconf's non-zero status and kills
  # the whole script.  It did exactly that — build and install had both succeeded.
  "$OUT/pkg-config" --cflags --libs "$n" 2>&1 | head -2 || true
done
echo
echo "-- nonexistent module must fail cleanly --"
if "$OUT/pkg-config" --exists definitely-not-here 2>&1; then rc=0; else rc=$?; fi
echo "exit=$rc (want non-zero — that IS the test)"
