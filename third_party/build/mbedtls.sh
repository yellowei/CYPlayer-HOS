#!/usr/bin/env bash
# mbedtls 3.6.7 — the TLS provider (design D14). Apache-2.0 side of the dual licence.
#
# Untrusted-data rule: the archive was extracted into its own dir on the native fs
# ($SRC/mbedtls); this script lives in the repo and passes paths as arguments.
# GEN_FILES=Off also keeps CMake from pointing Python at the downloaded tree.
set -euo pipefail
. "$(dirname "$0")/paths.sh"

NAME="mbedtls"
# Must be the CLONE (get-mbedtls.sh), not the GitHub tag tarball: mbedtls's CMakeLists
# hard-fails without framework/CMakeLists.txt, and the tarball carries no submodules.
D="${MBEDTLS_SRC:-$SRC/mbedtls-3.6.7}"
B="$BLD/$NAME-$ABI"
JOBS=4                                  # host RAM is tight; do not use nproc here

[ -f "$D/CMakeLists.txt" ] || { echo "FATAL: no CMakeLists.txt in $D"; exit 1; }
echo "=== source ==="
grep -m1 'MBEDTLS_VERSION_STRING ' "$D/include/mbedtls/build_info.h" | sed 's/^/  /'
echo "  licence: $(head -1 "$D/LICENSE" 2>/dev/null)"

echo
echo "=== config: threading on (task 5.2) ==="
# libssh's mbedTLS backend refuses to initialise against a single-threaded mbedTLS:
# crypto_thread_init() returns SSH_ERROR unless MBEDTLS_THREADING_ALT or _PTHREAD is
# defined, and ssh_init() then answers -11 forever (measured on the emulator 2026-12-13,
# first as a NULL-call crash in the handshake, then as the bare -11 once the retry patch
# let the failure show).  The SDK supports eight concurrent instances, so the TLS stack
# has to be the threaded one anyway.  config.py is mbedTLS's own switch; it is idempotent.
python3 "$D/scripts/config.py" set MBEDTLS_THREADING_C
python3 "$D/scripts/config.py" set MBEDTLS_THREADING_PTHREAD
grep -nE '^#define MBEDTLS_THREADING_(C|PTHREAD)' "$D/include/mbedtls/mbedtls_config.h" | sed 's/^/  /'

echo
echo "=== configure ==="
rm -rf "$B/cmake-out"; mkdir -p "$B/cmake-out"
cmake -S "$D" -B "$B/cmake-out" \
  -DCMAKE_TOOLCHAIN_FILE="$BUILD/ohos-toolchain.cmake" \
  -DCMAKE_INSTALL_PREFIX="$OUT" \
  -DCMAKE_BUILD_TYPE=Release \
  -DENABLE_TESTING=Off \
  -DENABLE_PROGRAMS=Off \
  -DUSE_STATIC_MBEDTLS_LIBRARY=On \
  -DUSE_SHARED_MBEDTLS_LIBRARY=Off \
  -DGEN_FILES=Off \
  -DMBEDTLS_FATAL_WARNINGS=Off \
  -DDISABLE_PACKAGE_CONFIG_AND_INSTALL=Off \
  2>&1 | tail -25

echo
echo "=== build (-j$JOBS) ==="
cmake --build "$B/cmake-out" -j"$JOBS" 2>&1 | tail -15

echo
echo "=== install ==="
cmake --install "$B/cmake-out" 2>&1 | tail -20

echo
echo "=== what landed in prebuilt ==="
ls -l "$OUT/lib"/*.a 2>/dev/null | sed 's/^/  /'
echo "  pkgconfig:"; ls "$OUT/lib/pkgconfig" 2>/dev/null | sed 's/^/    /'
echo "  headers:";   ls "$OUT/include"      2>/dev/null | sed 's/^/    /'

echo
echo "=== verify: really aarch64, and exports what FFmpeg will call ==="
for a in libmbedtls.a libmbedx509.a libmbedcrypto.a; do
  [ -f "$OUT/lib/$a" ] || { echo "  $a MISSING"; continue; }
  printf '  %-16s %s objects, %s B\n' "$a" "$("$NM" "$OUT/lib/$a" 2>/dev/null | grep -c ':$' )" "$(wc -c <"$OUT/lib/$a")"
  "$READELF" -h "$(ls "$B/cmake-out/library"/*.a 2>/dev/null | sed -n 1p)" 2>/dev/null | grep -i machine | tr -s ' ' | sed 's/^/    /'
  break
done
echo "  -- FFmpeg's mbedtls entry points --"
"$NM" "$OUT/lib/libmbedtls.a" 2>/dev/null | grep -E ' T (mbedtls_version_get_number|mbedtls_ssl_setup|mbedtls_ssl_handshake|mbedtls_pk_sign|mbedtls_ctr_drbg_seed)' | sed 's/^/    /'
"$NM" "$OUT/lib/libmbedcrypto.a" 2>/dev/null | grep -E ' T mbedtls_ctr_drbg_seed' | sed 's/^/    /'

echo
echo "=== the .pc file FFmpeg's require_pkg_config will read ==="
[ -f "$OUT/lib/pkgconfig/mbedtls.pc" ] && cat "$OUT/lib/pkgconfig/mbedtls.pc" | sed 's/^/  /' || echo "  no mbedtls.pc — FFmpeg would fail here"
echo
echo "-- and what our pkgconf answers --"
"$PKGCONFIG" --modversion mbedtls 2>&1 | sed 's/^/  modversion: /'
"$PKGCONFIG" --cflags --libs --static mbedtls 2>&1 | sed 's/^/  cflags+libs: /'
