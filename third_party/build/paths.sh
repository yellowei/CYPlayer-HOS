#!/usr/bin/env bash
# Shared layout for the cross-compile scripts. Source it, don't execute it.
#
# Layout decision (measured, not guessed):
#   Sources, build objects AND the sysroot copy live on the WSL NATIVE filesystem —
#   ~54x faster for many-small-file work than /mnt/e (65ms vs 3606ms per 2000 files
#   on this box). Only the final artifacts land back in the repo, because those get
#   committed.
#
# Toolchain decision (2026-10-19): the Linux-host OHOS clang 15.0.4, run natively
#   in WSL. Chosen over the DevEco SDK's Windows-host clang because the whole chain
#   then never touches a Windows process — no WSL interop, so none of the
#   binfmt_misc fragility that shows up when the host runs out of memory. It is the
#   SAME VERSION as the SDK's clang, so behaviour is predictable, and it is
#   self-sufficient: no CRT shim needed (compile, link .so, link exe and
#   link-against-archive all verified; output is real OHOS aarch64 ELF with a musl
#   interpreter and .note.ohos.ident).
#   Source: repo.huaweicloud.com/harmonyos/compiler/clang/15.0.4-57fd63_sp3/linux/
#   clang_linux-x86_64-57fd63-0530_sp3.tar.bz2 — 488.4 MiB, sha256 verified.
#   NB: that repo's `latest/` is NOT latest (it points at clang 10, a 2021 build),
#   and `llvm-*.tar.gz` there is stock LLVM with no clang and no lld.

NATIVE="${NATIVE:-$HOME/cybuild}"
SRC="$NATIVE/src"
BLD="$NATIVE/build"

# Derived from this script's own location, not hardcoded — the old
# `/mnt/e/GitHub/CYPlayer-HOS` literal pinned the whole chain to one box.  This file sits
# at <repo>/third_party/build/paths.sh, so the climb is TWO levels, not three.  Defaults
# are unchanged so this box keeps doing exactly what it did.
REPO="${REPO:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
BUILD="$REPO/third_party/build"
# Fail loud, before anything is created: a wrong climb looks exactly like a plausible path
# (it did — one extra `..` silently yielded /mnt/e/GitHub and the mkdir below would have
# populated it), so assert the derivation instead of trusting it.
if [ ! -f "$BUILD/paths.sh" ]; then
  printf 'FATAL: derived REPO=%s does not contain third_party/build/paths.sh — sourced from the wrong cwd, or the climb is wrong\n' "$REPO" >&2
  exit 1
fi

# ABI selects everything downstream — output dir, clang --target, and whether asm is
# even available.  arm64-v8a assembles with the compiler itself (no nasm needed);
# x86_64 needs nasm/yasm, which this box does not have, so FFmpeg's own configure
# demands --disable-x86asm there — in ITS words, "a crippled build".  Acceptable for
# the emulator abi; do not quote emulator performance numbers to anyone.
ABI="${ABI:-arm64-v8a}"
case "$ABI" in
  arm64-v8a) TARGET_DEFAULT="aarch64-linux-ohos"; ABI_ASM="--enable-asm";     ABI_ARCH="aarch64" ;;
  x86_64)    TARGET_DEFAULT="x86_64-linux-ohos";  ABI_ASM="--disable-x86asm";  ABI_ARCH="x86_64" ;;
  *) printf 'FATAL: unknown ABI "%s" (arm64-v8a | x86_64)\n' "$ABI" >&2; exit 1 ;;
esac
# ABI_ARCH is FFmpeg's --arch value, and it must be DERIVED like the two beside it.
# ffmpeg.sh had `--arch=aarch64` hardcoded, which was invisible on abi #1 (it happened
# to be right) and fatal on abi #2: configure then put libavcodec/aarch64/*.S in the
# OBJS list while clang was really emitting x86_64, and the assembler died on ARM
# mnemonics.  Same trap as TARGET below — never use `${ABI_ARCH:-...}`.
export ABI_ARCH
OUT="$REPO/third_party/prebuilt/$ABI"

# Host tools we built ourselves (they RUN in WSL; they emit aarch64 output).
TOOLS="$REPO/third_party/tools"
PKGCONFIG="${PKGCONFIG:-$TOOLS/bin/pkg-config}"   # pkgconf 2.3.0, built from Makefile.lite
# On macOS this whole self-build is unnecessary — Homebrew ships a normal pkgconf, and the
# Makefile.lite macro bug below is a "build our own pkgconf-lite on Linux" problem.  Set
# PKGCONFIG=pkg-config there.  The two PKG_CONFIG_SYSTEM_* filters below are NOT
# Linux-specific though — pruning system dirs is core pkgconf behaviour.

# ALWAYS derive TARGET from ABI — do not use ${TARGET:-...} here.  build-all.sh
# re-sources this file once per ABI, and a `:-` default would keep the FIRST abi's
# value, quietly building aarch64 twice and calling the second one x86_64.
# Force it with TARGET_OVERRIDE if you ever need to.
TARGET="${TARGET_OVERRIDE:-$TARGET_DEFAULT}"
# Exported so ohos-toolchain.cmake can read the ABI out of the environment — CMake
# re-reads that file from inside its own check-build, where shell variables do not
# survive.
export ABI TARGET

# Env-overridable, defaults unchanged.  On macOS there is no downloadable toolchain here:
# Huawei's clang repo is linux/-only (checked across three versions, 2026-10-20), so
# TCROOT points at the SDK's own bundled llvm — and the $TCROOT/bin/clang pattern below
# still holds.  The sysroot copy is a WSL thing too (the 54x note above); on macOS the repo
# is already on the native fs, so point SYSROOT straight at the SDK's.
TCROOT="${TCROOT:-$NATIVE/clang15/clang_linux-x86_64-57fd63-0530_sp3}"
SYSROOT="${SYSROOT:-$NATIVE/sysroot}"          # native-fs copy of the SDK sysroot (60 MB, cp -a)

# pkgconf prunes -I/-L for any dir it considers a SYSTEM dir (its own
# --keep-system-cflags), and pkgconf-lite has no runtime way to keep them.  Our
# prebuilt tree is NOT a system dir — it is a staging prefix — so it must not be
# in the filter list.  Do NOT rebuild pkgconf for this: the filter list is read
# from these two env vars (libpkgconf/client.c:116-124, and that path is NOT
# compiled out by PKGCONF_LITE), so pointing them at the real system dirs is the
# correct fix.  Without this, `pkgconf --cflags mbedtls` prints nothing and
# FFmpeg's check_pkg_config silently concludes mbedtls is absent -> HTTPS drops.
# Must be set AFTER SYSROOT, and exported: FFmpeg's configure runs pkg-config as
# a subprocess and inherits the environment.
export PKG_CONFIG_SYSTEM_INCLUDE_PATH="$SYSROOT/usr/include"
export PKG_CONFIG_SYSTEM_LIBRARY_PATH="$SYSROOT/usr/lib"
export PKG_CONFIG_PATH="$OUT/lib/pkgconfig"

CC="$TCROOT/bin/clang"
CXX="$TCROOT/bin/clang++"
AR="$TCROOT/bin/llvm-ar"
RANLIB="$TCROOT/bin/llvm-ranlib"
NM="$TCROOT/bin/llvm-nm"
STRIP="$TCROOT/bin/llvm-strip"
READELF="$TCROOT/bin/llvm-readelf"

# Exported so ohos-toolchain.cmake can pick the toolchain and sysroot out of the
# environment instead of a literal — it re-reads that file from inside its own
# check-build, where shell variables do not survive.  (ABI/TARGET are exported above.)
export NATIVE SRC BLD REPO BUILD TOOLS PKGCONFIG TCROOT SYSROOT
# OUT is exported for ohos-toolchain.cmake: a component that CONSUMES another prebuilt
# component (libssh -> mbedtls) needs find_package to see the staging prefix, and the
# toolchain restricts library/include searches to CMAKE_FIND_ROOT_PATH (ONLY).  Without
# this, mbedtls's config files are invisible and libssh silently falls back to OpenSSL.
export OUT

# REQUIRED. Without it clang falls back to /usr/bin/ld, which only knows x86_64
# emulations and dies with "unrecognised emulation mode: aarch64linux".
LDTARGET="-fuse-ld=lld"

# Baseline flags for everything we cross-compile: PIC because it all ends up
# inside the delivered .so, and the OHOS ABI needs it.
XFLAGS="-fPIC -O2 -D_FORTIFY_SOURCE=2"

# --- fallback only: the Windows-host clang + path shim, still working ----------
SHIM="$REPO/third_party/build/shim"
SYSROOT_WIN='C:/Program Files/Huawei/DevEco Studio/sdk/default/openharmony/native/sysroot'

mkdir -p "$SRC" "$BLD" "$OUT/lib" "$OUT/lib/pkgconfig" "$OUT/include" "$OUT/bin"
