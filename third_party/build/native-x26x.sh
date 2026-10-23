#!/usr/bin/env bash
# Give the REFERENCE-side native build libx264 and libx265, so golden.sh can synthesise h264
# and h265 golden sources (task 2.3): FFmpeg has no native h264/h265 ENCODER — these two
# external ones are the only way — and the golden set needs both codecs because D6 names both.
#
# GPL here is fine and already was: this build is the reference TOOL that makes the fixtures
# (it already ran --enable-gpl), not the shipped artifact — the shipped cross build stays LGPL
# (D12).  The fixtures are committed once; the baseline is the reference DECODER's output on the
# committed fixture, so which encoder made the fixture never touches the baseline's determinism.
#
# Untrusted-data rule: each source sits in its own dir under src/ (x264 cloned at the pin, x265
# extracted from the dl/ tarball); this script lives in the repo and passes paths as arguments.
# The pins are recorded here, not guessed, and verified on every run:
#   x264  0480cb05fa188d37ae87e8f4fd8f1aea3711f7ee  (code.videolan.org HEAD at first fetch,
#                                                     2026-10-23)
#   x265  x265_4.2.tar.gz  sha256 40b1ea0453e0309f0eba934e0ddf533f8f6295966679e8894e8f1c1c8d5e1210
set -uo pipefail
. "$(dirname "$0")/paths.sh"

PREFIX="$NATIVE"
X264_PIN="0480cb05fa188d37ae87e8f4fd8f1aea3711f7ee"
X265_SHA256="40b1ea0453e0309f0eba934e0ddf533f8f6295966679e8894e8f1c1c8d5e1210"
NATIVE_BUILD="$BLD/../native-build"

[ "$(git -C "$SRC/x264" rev-parse HEAD 2>/dev/null)" = "$X264_PIN" ] \
  || { echo "FATAL: src/x264 is not at the pin ($X264_PIN)"; exit 1; }
[ "$(sha256sum "$NATIVE/dl/x265_4.2.tar.gz" 2>/dev/null | cut -d' ' -f1)" = "$X265_SHA256" ] \
  || { echo "FATAL: dl/x265_4.2.tar.gz does not match the recorded sha256"; exit 1; }
[ -f "$SRC/x265/source/CMakeLists.txt" ] \
  || { echo "FATAL: src/x265/source/CMakeLists.txt missing — extract the tarball first"; exit 1; }
[ -d "$NATIVE_BUILD" ] || { echo "FATAL: no native build dir at $NATIVE_BUILD"; exit 1; }

echo "=== x264 (static, into $PREFIX) ==="
# --disable-asm because this box has no nasm (paths.sh says so) — and asm is irrelevant here
# anyway: the fixture is committed once, and the baseline is the reference DECODER's output on
# the committed fixture, not the encoder's output.  x264's own message asked for this flag.
cd "$SRC/x264"
./configure --prefix="$PREFIX" --disable-asm --enable-static \
  && make -j"$(nproc)" && make install || { echo "FATAL: x264 build"; exit 1; }

echo "=== x265 (static, into $PREFIX) ==="
cmake -S "$SRC/x265/source" -B "$BLD/x265" -DCMAKE_INSTALL_PREFIX="$PREFIX" \
      -DENABLE_SHARED=OFF -DENABLE_ASM=OFF -DCMAKE_BUILD_TYPE=Release \
  && cmake --build "$BLD/x265" -j"$(nproc)" && cmake --install "$BLD/x265" \
  || { echo "FATAL: x265 build"; exit 1; }

echo "=== ffmpeg reconfigure (original flags + the two encoders) ==="
# WSL has no pkg-config (the original native build had no external libs and never needed one),
# so put the repo's own pkgconf on PATH — FFmpeg's configure falls back to `false` (a stub that
# always fails) when it cannot find one, which is exactly the "x264 not found using pkg-config"
# it reported on the first run of this script.  paths.sh already names it as PKGCONFIG.
export PATH="$TOOLS/bin:$PATH"
export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig"
[ "$(command -v pkg-config)" = "$TOOLS/bin/pkg-config" ] || echo "  note: pkg-config on PATH is not the repo's pkgconf"
[ -x "$PREFIX/bin/pkg-config" ] && echo "  pkg-config: $PREFIX/bin/pkg-config"
echo "  x264.pc: $([ -e "$PREFIX/lib/pkgconfig/x264.pc" ] && echo present || echo MISSING)"
echo "  x265.pc: $([ -e "$PREFIX/lib/pkgconfig/x265.pc" ] && echo present || echo MISSING)"
cd "$NATIVE_BUILD"
# --pkg-config-flags=--static is load-bearing, not decoration: libx265.a is C++, and FFmpeg's
# default link test uses plain `pkg-config --libs`, which omits Libs.private — so -lstdc++/-lm
# never reach the link test and it dies on __cxxabiv1 vtables / operator delete / pow
# (measured 2026-10-23; x264, pure C, passes the same test without this).  --static makes
# pkg-config print Libs.private too, which is exactly what a static-lib link needs.
#
# --extra-libs with FULL PATHS to native libm and libmvec — the mechanism is measured, not
# guessed (diag-link3/4/5.sh, 2026-10-23): the cross sysroot's aarch64 dir sits on the link line
# (it comes in through the cross zlib.pc's -L, and ld collects ALL -L dirs globally, before the
# default dirs), so every plain -lm on the line resolves to the aarch64 libm.so, gets skipped as
# incompatible, and native libm never lands on the line at all — libavfilter's exp then resolves
# only via transitive DT_NEEDED and dies with "DSO missing from command line" on ffmpeg_g and
# ffprobe_g.  x265's C++ vectorization adds the libmvec side (_ZGVbN2v_log2 and friends).  A
# full path bypasses the search; appending both at the end of the line is what made the exact
# make -n command link.  (Reordering --no-as-needed does NOT fix it — as-needed was never the
# mechanism; and the ORIGINAL native build, with no external libs and no cross -L on the line,
# never hit this.)
../src/ffmpeg-7.1.5/configure --enable-gpl --disable-doc --disable-x86asm \
  --enable-libx264 --enable-libx265 --pkg-config-flags=--static \
  --extra-libs="/lib/x86_64-linux-gnu/libm.so.6 /lib/x86_64-linux-gnu/libmvec.so.1" \
  --prefix="$PREFIX" \
  && make -j"$(nproc)" && make install || { echo "FATAL: ffmpeg rebuild"; exit 1; }

echo "=== proof ==="
"$PREFIX/bin/ffmpeg" -hide_banner -encoders 2>/dev/null | grep -E 'libx26[45]' | sed 's/^/  /'
