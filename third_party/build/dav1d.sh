#!/usr/bin/env bash
# dav1d 1.5.4 — the software AV1 decoder.  FFmpeg 7.1.5 has no native AV1 decoder: the
# only thing in its tree is `av1dec.c`, the OH_AVCodec hwaccel wrapper, so a build without
# libdav1d draws ZERO frames on an av01 file (measured: sdk-consumer 1.5, 2026-12-05).
#
# Why dav1d and not libaom: dav1d is BSD-2-Clause, hand-written NEON/AVX2, roughly 2-3x
# the speed of libaom's decoder at a fraction of the size.  Both bitdepths are built
# (8 + 16) because 10-bit AV1 is common in HDR sources and the decoder picks per stream.
#
# This is the only component built with meson — the tool gate below is load-bearing: a
# build host without meson/ninja must FAIL here, not quietly produce a package whose AV1
# support is the hwaccel wrapper again (spec: build-and-package / 构建机缺 dav1d 的构建工具).
#
# Untrusted-data rule: the tarball is verified against a pinned sha256 and extracted into
# its own dir on the native fs; this script lives in the repo and passes paths as args.
set -uo pipefail
. "$(dirname "$0")/paths.sh"

VER="1.5.4"
SHA256="686616b7c69eb88d44459391ab25cac13b6647a3b288835c5784e71c1514a5c5"
D="$SRC/dav1d-$VER"
B="$BLD/dav1d-$VER-$ABI"
JOBS=4

GATE_ONLY=0
for a in "$@"; do
  case "$a" in
    --gate-only) GATE_ONLY=1 ;;
    *) printf 'unknown arg: %s   (usage: dav1d.sh [--gate-only])\n' "$a" >&2; exit 2 ;;
  esac
done

# --- tool gate -------------------------------------------------------------------------
# Host tools live outside the repo (they are host binaries, not deliverable artifacts):
# $NATIVE/host-tools/bin is the no-root install described in the failure message.
HOST_TOOLS="${DAV1D_HOST_TOOLS:-$NATIVE/host-tools}"
MESON="$(command -v meson 2>/dev/null || true)"
NINJA="$(command -v ninja 2>/dev/null || true)"
[ -n "$MESON" ] || { [ -x "$HOST_TOOLS/bin/meson" ] && MESON="$HOST_TOOLS/bin/meson"; }
[ -n "$NINJA" ] || { [ -x "$HOST_TOOLS/bin/ninja" ] && NINJA="$HOST_TOOLS/bin/ninja"; }
if [ -z "$MESON" ] || [ -z "$NINJA" ]; then
  echo "FATAL: dav1d needs meson and ninja; this host has neither on PATH nor under $HOST_TOOLS/bin."
  echo "       Install them without root (two commands, copy-paste):"
  echo "         curl -L https://github.com/mesonbuild/meson/releases/download/1.6.1/meson-1.6.1.tar.gz -o /tmp/meson.tgz && mkdir -p $HOST_TOOLS/dl $HOST_TOOLS/bin && tar xzf /tmp/meson.tgz -C $HOST_TOOLS/dl && printf '#!/bin/sh\\nexec python3 %s/dl/meson-1.6.1/meson.py \"\$@\"\\n' \"$HOST_TOOLS\" > $HOST_TOOLS/bin/meson && chmod +x $HOST_TOOLS/bin/meson"
  echo "         curl -L https://github.com/ninja-build/ninja/releases/download/v1.12.1/ninja-linux.zip -o /tmp/ninja.zip && python3 -m zipfile -e /tmp/ninja.zip $HOST_TOOLS/bin && chmod +x $HOST_TOOLS/bin/ninja"
  echo "       (a package manager works too: apt install meson ninja-build, or pipx install meson ninja)"
  exit 1
fi
echo "=== host tools ==="
printf '  meson: %s (%s)\n' "$MESON" "$("$MESON" --version 2>/dev/null)"
printf '  ninja: %s (%s)\n' "$NINJA" "$("$NINJA" --version 2>/dev/null)"
[ "$GATE_ONLY" = 1 ] && { echo "  (--gate-only: stopping here)"; exit 0; }
# meson shells out to `ninja` by name when it measures the version, so a ninja that lives
# beside meson (not on PATH) still has to be reachable.  Export both ways: PATH for the
# child processes, NINJA for meson's own detection.
export PATH="$(dirname "$MESON"):$(dirname "$NINJA"):$PATH"
export NINJA
echo

# --- fetch -----------------------------------------------------------------------------
echo "=== fetch dav1d $VER ==="
DL="$NATIVE/dl-dav1d"
mkdir -p "$DL"
if [ ! -f "$DL/dav1d-$VER.tar.xz" ]; then
  echo "  downloading..."
  curl -L --fail -o "$DL/dav1d-$VER.tar.xz.part" \
    "https://downloads.videolan.org/pub/videolan/dav1d/$VER/dav1d-$VER.tar.xz" 2>&1 | tail -2 | sed 's/^/  /'
  mv "$DL/dav1d-$VER.tar.xz.part" "$DL/dav1d-$VER.tar.xz"
fi
got=$(sha256sum "$DL/dav1d-$VER.tar.xz" | awk '{print $1}')
if [ "$got" != "$SHA256" ]; then
  echo "FATAL: sha256 mismatch for dav1d-$VER.tar.xz"; echo "  want $SHA256"; echo "  got  $got"; exit 1
fi
echo "  sha256 ok: $SHA256"
if [ -e "$D" ]; then
  echo "  source already extracted, reusing $D"
else
  mkdir -p "$D"
  tar -xf "$DL/dav1d-$VER.tar.xz" -C "$SRC"
  [ -f "$D/meson.build" ] || { echo "FATAL: extraction produced no meson.build"; exit 1; }
  echo "  extracted $D"
fi
echo

# --- meson cross file ------------------------------------------------------------------
# One file per build tree: --target and --sysroot are what turn the host clang into the
# OHOS cross compiler (same pattern as ohos-toolchain.cmake for the CMake components).
CROSS="$B/cross-file.txt"
mkdir -p "$B"
case "$ABI" in
  arm64-v8a) CPU_FAMILY="aarch64"; CPU="aarch64" ;;
  x86_64)    CPU_FAMILY="x86_64";  CPU="x86_64" ;;
esac
cat > "$CROSS" <<EOF
[binaries]
c = '$CC'
ar = '$AR'
strip = '$STRIP'

[built-in options]
c_args = ['--target=$TARGET', '--sysroot=$SYSROOT', '-fPIC', '-O2', '-D_FORTIFY_SOURCE=2', '-fvisibility=hidden']
c_link_args = ['--target=$TARGET', '--sysroot=$SYSROOT', '-fuse-ld=lld']

[host_machine]
system = 'linux'
cpu_family = '$CPU_FAMILY'
cpu = '$CPU'
endian = 'little'
EOF

# x86_64 asm needs nasm, which this box does not have.  Aarch64 asm is compiler-only and
# always stays on.  Turning asm off costs speed on the EMULATOR only — the device abi keeps
# its NEON path, so this is not a product-behaviour trade.
ASM_ARG=""
if [ "$ABI" = "x86_64" ] && ! command -v nasm >/dev/null 2>&1; then
  ASM_ARG="-Denable_asm=false"
  echo "  note: no nasm on this host — building x86_64 without asm (emulator numbers are a floor)"
fi

echo "=== meson setup ($ABI) ==="
rm -rf "$B/build"; mkdir -p "$B/build"
"$MESON" setup "$B/build" "$D" \
  --cross-file "$CROSS" \
  --prefix "$OUT" \
  --libdir lib \
  -Ddefault_library=static \
  -Denable_tools=false \
  -Denable_tests=false \
  -Denable_examples=false \
  -Denable_docs=false \
  ${ASM_ARG} \
  2>&1 | tail -25 | sed 's/^/  /'
rc=${PIPESTATUS[0]}
echo "  meson exit=$rc"
[ "$rc" = 0 ] || { echo "FATAL: meson setup failed — log at $B/build/meson-logs/meson-log.txt"; exit "$rc"; }
echo

echo "=== what it decided ==="
grep -E "^(Project version|  Bitdepths|  Assembly|  Tools|  Tests|  Examples)" -A0 "$B/build/meson-logs/meson-log.txt" 2>/dev/null | head -10 | sed 's/^/  /' || true
echo

echo "=== build (-j$JOBS) + install ==="
"$NINJA" -C "$B/build" -j "$JOBS" 2>&1 | tail -6 | sed 's/^/  /'
b=${PIPESTATUS[0]}
echo "  ninja exit=$b"
[ "$b" = 0 ] || { echo "FATAL: build failed"; exit "$b"; }
"$NINJA" -C "$B/build" install 2>&1 | tail -6 | sed 's/^/  /'
i=${PIPESTATUS[0]}
echo "  install exit=$i"
[ "$i" = 0 ] || { echo "FATAL: install failed"; exit "$i"; }
echo

echo "=== what landed ==="
ls -l "$OUT/lib"/libdav1d.a 2>/dev/null | sed 's/^/  /'
ls -l "$OUT/lib/pkgconfig"/dav1d.pc 2>/dev/null | sed 's/^/  /'
ls "$OUT/include"/dav1d 2>/dev/null | sed 's/^/    /'
echo "  pkgconf says: cflags=[$("$PKGCONFIG" --cflags dav1d 2>&1)] libs=[$("$PKGCONFIG" --libs --static dav1d 2>&1)]"
echo

echo "=== verify: the abi, and the entry points FFmpeg's wrapper calls ==="
"$READELF" -h "$OUT/lib/libdav1d.a" 2>/dev/null | grep -iE 'Class|Machine' | sed 's/^/  /'
for s in dav1d_open dav1d_send_data dav1d_get_picture dav1d_close; do
  hit=$("$NM" "$OUT/lib/libdav1d.a" 2>/dev/null | grep -E " T $s\$" | head -1 || true)
  [ -n "$hit" ] && mark=present || mark=MISSING
  printf '  %-18s %s\n' "$s" "$mark"
done
echo
