#!/usr/bin/env bash
# Why does FFmpeg's configure find x264 but not x265, when both .pc files exist?
# Mirror native-x26x.sh's environment exactly, then ask pkgconf directly — its own
# --print-errors answer is the diagnosis.  Read-only; safe to run any time.
set -uo pipefail
. "$(dirname "$0")/paths.sh"
export PATH="$TOOLS/bin:$PATH"
export PKG_CONFIG_PATH="$NATIVE/lib/pkgconfig"
echo "pkg-config on PATH: $(command -v pkg-config)"
echo "PKG_CONFIG_PATH=$PKG_CONFIG_PATH"
echo "PKG_CONFIG_SYSTEM_INCLUDE_PATH=$PKG_CONFIG_SYSTEM_INCLUDE_PATH"
echo "PKG_CONFIG_SYSTEM_LIBRARY_PATH=$PKG_CONFIG_SYSTEM_LIBRARY_PATH"
echo "--- pkgconfig dir:"
ls -la "$NATIVE/lib/pkgconfig/"
for m in x264 x265; do
  echo "--- $m: exists check:"
  pkg-config --exists --print-errors "$m"; echo "    rc=$?"
  echo "--- $m: cflags/libs:"
  pkg-config --cflags --libs "$m"; echo "    rc=$?"
  echo "--- $m: version:"
  pkg-config --modversion "$m"; echo "    rc=$?"
done
echo "--- x264.pc contents:"
cat "$NATIVE/lib/pkgconfig/x264.pc"
echo "--- x265.pc contents:"
cat "$NATIVE/lib/pkgconfig/x265.pc"
echo "--- the .pc the tarball shipped (unmodified template output):"
find "$SRC/x265" -name 'x265.pc.in' -exec cat {} \; 2>/dev/null
echo "--- config.log: the x265 lines from the last configure:"
grep -i 'x265' "$NATIVE/native-build/ffbuild/config.log" 2>/dev/null | tail -30
