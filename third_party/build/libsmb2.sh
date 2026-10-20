#!/usr/bin/env bash
# libsmb2 6.2 — the SMB2/3 provider. Per D3 (corrected 2026-10) nothing in FFmpeg
# consumes it: OUR AVIO bridge calls it directly. So it must build, install a .pc,
# and export the API the bridge needs — that is the acceptance bar here.
#
# Untrusted-data rule: clone into its own new empty dir on the native fs; this
# script lives in the repo and passes paths as arguments.
set -euo pipefail
. "$(dirname "$0")/paths.sh"

TAG="libsmb2-6.2"                    # pinned — the spec requires reproducible builds
D="$SRC/libsmb2-$TAG"
B="$BLD/libsmb2-$TAG-$ABI"
JOBS=4

# The SOURCE is shared between abis (one clone, two build trees), so a second abi must
# be able to reuse it — the old "refuse if the dir exists" guard was written when this
# script only ever ran once.
if [ -e "$D" ]; then
  echo "=== source already present, reusing ==="
else
  echo "=== clone at the pinned tag ==="
  mkdir -p "$D"
  ( cd "$BLD" && timeout 300 git clone --depth 1 --branch "$TAG" \
      https://github.com/sahlberg/libsmb2.git "$D" 2>&1 | tail -3 | sed 's/^/  /' )
fi
[ -f "$D/CMakeLists.txt" ] || { echo "FATAL: no CMakeLists.txt in $D"; exit 1; }
echo "  pinned: $TAG @ $(git -C "$D" rev-parse HEAD 2>/dev/null)"

echo
echo "=== configure ==="
rm -rf "$B/cmake-out"; mkdir -p "$B/cmake-out"
cmake -S "$D" -B "$B/cmake-out" \
  -DCMAKE_TOOLCHAIN_FILE="$BUILD/ohos-toolchain.cmake" \
  -DCMAKE_INSTALL_PREFIX="$OUT" \
  -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_SHARED_LIBS=Off \
  -DENABLE_EXAMPLES=Off \
  -DENABLE_UTILS=Off \
  -DENABLE_LIBDCERPC=Off \
  -DENABLE_LIBKRB5=Off \
  -DENABLE_GSSAPI=Off \
  -DENABLE_LIBQUIC=Off \
  -DENABLE_RDMA=Off \
  2>&1 | tail -30

echo
echo "=== what the CMake actually decided (the optional deps must be OFF) ==="
grep -iE "krb5|gssapi|quic|rdma|dcerpc|crypto|openssl|zlib" "$B/cmake-out/CMakeCache.txt" 2>/dev/null | grep -v "^//" | sed 's/^/  /' | head -15 || true

echo
echo "=== build (-j$JOBS) ==="
cmake --build "$B/cmake-out" -j"$JOBS" 2>&1 | tail -12

echo
echo "=== install ==="
cmake --install "$B/cmake-out" 2>&1 | tail -12

echo
echo "=== what landed ==="
ls -l "$OUT/lib"/libsmb2*.a 2>/dev/null | sed 's/^/  /'
echo "  pkgconfig:"; ls "$OUT/lib/pkgconfig" 2>/dev/null | sed 's/^/    /'
echo "  headers:";   ls "$OUT/include" 2>/dev/null | sed 's/^/    /'

echo
echo "=== verify: really aarch64 ==="
# No `find | head` — under `set -euo pipefail` the pipe reader exits first, find eats
# SIGPIPE (141) and the script dies AFTER a successful build.  `-print -quit` does the
# same job with no pipe.  And no `[ -n "$O" ] && ...` either: the false branch returns
# non-zero, which is exactly what set -e acts on.  This killed the first clean runs.
O=$(find "$B/cmake-out" -name "*.o" -print -quit 2>/dev/null)
if [ -n "$O" ]; then
  "$READELF" -h "$O" 2>/dev/null | grep -iE 'class|machine' | tr -s ' ' | sed 's/^/  /'
fi

echo
echo "=== the API our bridge will call — must all be here ==="
# Names verified against the archive, not guessed (2026-10-20).  libsmb2 has no
# smb2_set_user_name / smb2_set_domain_name / smb2_stat64 — the real ones are
# smb2_set_user / smb2_set_domain / smb2_stat — and there is no smb2_set_session_flags
# function at all (that knob is smb2_set_authentication).  A list of invented names
# makes this check report misses that mean nothing.
for s in smb2_init_context smb2_destroy_context smb2_set_user smb2_set_password \
         smb2_set_domain smb2_set_authentication smb2_set_timeout smb2_connect_share \
         smb2_disconnect_share smb2_open smb2_close smb2_read smb2_pread smb2_lseek \
         smb2_stat smb2_fstat; do
  # `|| true` is load-bearing: this loop is a REPORT — a miss must print MISSING, not
  # kill the script — but under `set -euo pipefail` a no-match grep returns 1 and the
  # assignment inherits it.  That is exactly what ended the last clean runs.
  hit=$("$NM" "$OUT/lib/libsmb2.a" 2>/dev/null | grep -E " T $s\$" || true)
  if [ -n "$hit" ]; then mark=present; else mark=MISSING; fi
  printf '  %-26s %s\n' "$s" "$mark"
done

echo
echo "=== and what our pkgconf answers (the bridge build will ask the same way) ==="
"$PKGCONFIG" --modversion libsmb2 2>&1 | sed 's/^/  modversion: /'
"$PKGCONFIG" --cflags --libs --static libsmb2 2>&1 | sed 's/^/  cflags+libs: /'

echo
echo "=== licence text to carry into the third-party list (task 5.x) ==="
head -8 "$D/COPYING" 2>/dev/null | sed 's/^/  /'
