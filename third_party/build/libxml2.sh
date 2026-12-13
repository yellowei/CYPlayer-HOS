#!/usr/bin/env bash
# libxml2 2.12.10 — DASH/MPD parsing for FFmpeg's dash_demuxer (task 5.1).
# CMake build (the repo's other third-party components are CMake too, one toolchain file).
#
# Shape of the decision: exclude everything that needs a network stack of its own
# (HTTP/FTP), Python bindings, ICU, iconv, lzma — FFmpeg hands libxml2 a memory buffer
# and reads a tree back; none of the rest is reachable from that use.
set -euo pipefail
. "$(dirname "$0")/paths.sh"

VER="2.12.10"
D="${LIBXML2_SRC:-$SRC/libxml2-$VER}"
B="$BLD/libxml2-$VER-$ABI"
JOBS=4

[ -f "$D/CMakeLists.txt" ] || { echo "FATAL: no CMakeLists.txt in $D (run get-libxml2.sh first)"; exit 1; }

echo "=== source ==="
echo "  $D"
grep -m1 'LIBXML_DOTTED_VERSION' "$D/CMakeLists.txt" 2>/dev/null | sed 's/^/  /'

echo
echo "=== configure ==="
rm -rf "$B/cmake-out"; mkdir -p "$B/cmake-out"
cmake -S "$D" -B "$B/cmake-out" \
  -DCMAKE_TOOLCHAIN_FILE="$BUILD/ohos-toolchain.cmake" \
  -DCMAKE_INSTALL_PREFIX="$OUT" \
  -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_SHARED_LIBS=OFF \
  -DLIBXML2_WITH_PYTHON=OFF \
  -DLIBXML2_WITH_PROGRAMS=OFF \
  -DLIBXML2_WITH_TESTS=OFF \
  -DLIBXML2_WITH_LZMA=OFF \
  -DLIBXML2_WITH_ZLIB=OFF \
  -DLIBXML2_WITH_ICONV=OFF \
  -DLIBXML2_WITH_ICU=OFF \
  -DLIBXML2_WITH_HTTP=OFF \
  -DLIBXML2_WITH_FTP=OFF \
  -DLIBXML2_WITH_THREADS=ON \
  2>&1 | tail -25

echo
echo "=== build (-j$JOBS) ==="
cmake --build "$B/cmake-out" -j"$JOBS" 2>&1 | tail -12

echo
echo "=== install ==="
cmake --install "$B/cmake-out" 2>&1 | tail -15
# 2.12 installs ~3 MB of devhelp HTML — documentation for a library nobody reads from the
# prebuilt tree, and this tree is committed.  Drop it; the archive and headers stay.
rm -rf "$OUT/share/doc/libxml2"

echo
echo "=== what landed ==="
ls -l "$OUT/lib"/libxml2*.a 2>/dev/null | sed 's/^/  /'
echo "  pkgconfig:"; ls "$OUT/lib/pkgconfig" 2>/dev/null | sed 's/^/    /'
echo "  headers:";   ls "$OUT/include/libxml2/libxml" 2>/dev/null | head -6 | sed 's/^/    /' || true

# FFmpeg's require_pkg_config reads libxml-2.0.pc.  The 2.12 CMake build generates it;
# if a future bump stops doing that, this is the seam — fail loudly instead of letting
# configure silently drop libxml2 (the dav1d lesson: --enable-* degrades to nothing).
echo
echo "=== the .pc FFmpeg will read ==="
if [ -f "$OUT/lib/pkgconfig/libxml-2.0.pc" ]; then
  sed 's/^/  /' "$OUT/lib/pkgconfig/libxml-2.0.pc"
else
  echo "  no libxml-2.0.pc — writing one (the zlib.pc precedent in ffmpeg.sh)"
  cat > "$OUT/lib/pkgconfig/libxml-2.0.pc" <<EOF
prefix=$OUT
exec_prefix=\${prefix}
libdir=\${exec_prefix}/lib
includedir=\${prefix}/include
datarootdir=\${prefix}/share

Name: libXML
Version: $VER
Description: libXML library version2.
Requires:
Libs: -L\${libdir} -lxml2
Cflags: -I\${includedir}/libxml2
EOF
fi

echo
echo "=== verify: really aarch64, and the entry points FFmpeg calls ==="
"$READELF" -h "$(find "$B/cmake-out" -name '*.o' -print -quit)" 2>/dev/null | grep -iE 'Class|Machine' | tr -s ' ' | sed 's/^/  /'
for s in xmlReadMemory xmlDocGetRootElement xmlFirstElementChild xmlGetProp xmlStrcmp xmlFreeDoc; do
  hit=$("$NM" "$OUT/lib/libxml2.a" 2>/dev/null | grep -E " T $s\$" || true)
  if [ -n "$hit" ]; then mark=present; else mark=MISSING; fi
  printf '  %-24s %s\n' "$s" "$mark"
done

echo
echo "=== and what our pkgconf answers (FFmpeg asks exactly this way) ==="
"$PKGCONFIG" --modversion libxml-2.0 2>&1 | sed 's/^/  modversion: /'
"$PKGCONFIG" --cflags --libs --static libxml-2.0 2>&1 | sed 's/^/  cflags+libs: /'
