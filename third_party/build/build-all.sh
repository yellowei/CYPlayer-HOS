#!/usr/bin/env bash
# The "one command" from task 1.1's acceptance criterion:
#   验证：干净环境一键构建成功，产物入库 third_party/prebuilt/
#
# `build-all.sh --clean` wipes the component sources, build trees and prebuilt output,
# then rebuilds everything for every ABI.  It does NOT rebuild the toolchain or the
# sysroot copy — those are infrastructure, pinned by sha256 in design D2, and treating
# them as components would make the clean run re-download 488 MB to prove nothing.
#
# Three phases, deliberately:
#   1. FETCH  — once.  Sources are SHARED between ABIs; only build trees are per-ABI.
#      The fetch scripts refuse to write into an existing dir on purpose (the
#      untrusted-data rule: each archive gets its own new empty directory), so running
#      them per-ABI would make the second ABI die.  Fetching once respects that guard
#      instead of weakening it.
#   2. HOST TOOL — pkgconf, once.  It is a host tool and can only bake ONE default
#      search path; paths.sh exports PKG_CONFIG_PATH per ABI and that overrides it.
#   3. BUILD — per ABI, in dependency order.  FFmpeg goes last because it is the only
#      component that CONSUMES others (mbedtls via require_pkg_config, dav1d likewise) —
#      and dav1d sits immediately before it for that reason: FFmpeg's configure must find
#      dav1d.pc already installed or AV1 decodes to zero frames (see dav1d.sh).
set -uo pipefail
BUILD="$(cd "$(dirname "$0")" && pwd)"
. "$BUILD/paths.sh"

CLEAN=0
ABIS=()
for a in "$@"; do
  case "$a" in
    --clean) CLEAN=1 ;;
    arm64-v8a|x86_64) ABIS+=("$a") ;;
    *) printf 'unknown arg: %s   (usage: build-all.sh [--clean] [abi...])\n' "$a" >&2; exit 2 ;;
  esac
done
[ ${#ABIS[@]} -gt 0 ] || ABIS=(arm64-v8a x86_64)

declare -A RESULT
note() { RESULT["$1"]="$2"; printf '  %-22s %s\n' "$1" "$2"; }

run_step() { # $1=label $2=script
  printf '  %-22s ... ' "$1"
  if bash "$BUILD/$2" > "$BLD/log-$(echo "$1" | tr '/ ' '--').txt" 2>&1; then
    echo "ok"
    note "$1" ok
  else
    echo "FAILED rc=$?  (log: $BLD/log-$(echo "$1" | tr '/ ' '--').txt)"
    note "$1" FAILED
    return 1
  fi
}

echo "=== prerequisites (infrastructure, not rebuilt) ==="
ok=1
[ -x "$TCROOT/bin/clang" ]    || { echo "  MISSING toolchain: $TCROOT"; ok=0; }
[ -d "$SYSROOT/usr/include" ] || { echo "  MISSING sysroot copy: $SYSROOT"; ok=0; }
[ "$ok" = 1 ] || { echo "  -> run get-clang15-full.sh and the sysroot copy first"; exit 1; }
echo "  toolchain: $TCROOT"
echo "  sysroot  : $SYSROOT"
echo "  abis     : ${ABIS[*]}"
echo "  clean    : $CLEAN"

if [ "$CLEAN" = 1 ]; then
  echo
  echo "=== clean: wiping component sources, build trees and prebuilt output ==="
  # dl-ffmpeg is here because get-ffmpeg.sh refuses to write into an existing dir —
  # it is the only fetch-state dir the current chain creates, and leaving it would make
  # the clean run die on its own guard.  $NATIVE/dl, dl15, dl15f, llvm* are RETIRED
  # experiments, not this chain's state; clang15 and sysroot are infrastructure (D2).
  for d in "$SRC" "$BLD" "$NATIVE/dl-ffmpeg"; do
    [ -d "$d" ] && { echo "  rm -rf $d"; rm -rf "$d"; }
  done
  for abi in "${ABIS[@]}"; do
    d="$REPO/third_party/prebuilt/$abi"
    [ -d "$d" ] && { echo "  rm -rf $d"; rm -rf "$d"; }
  done
fi
mkdir -p "$SRC" "$BLD"

echo
echo "############ PHASE 1: fetch (once — sources are shared) ############"
# sonic and libsmb2 fetch their own source inside their build scripts, so they are not
# listed here.
for pair in "pkgconf:get-pkgconf.sh" "mbedtls:get-mbedtls.sh" "libxml2:get-libxml2.sh" \
            "libssh:get-libssh.sh" "ffmpeg:get-ffmpeg.sh"; do
  comp="${pair%%:*}"; script="${pair##*:}"
  run_step "fetch:$comp" "$script" || exit 1
done

echo
echo "############ PHASE 2: host tool (once) ############"
run_step "pkgconf" pkgconf.sh || exit 1

# The proof, per abi: everything discovered through pkgconf, nothing hardcoded.
LINKTEST='
#include <stdlib.h>
#include <stdint.h>
#include <stddef.h>
#include <time.h>
#include <libavformat/avformat.h>
#include <libavcodec/avcodec.h>
#include <libswscale/swscale.h>
#include <mbedtls/version.h>
#include <smb2/smb2.h>
#include <smb2/libsmb2.h>
#include <sonic.h>
#include <dav1d/dav1d.h>
#include <zlib.h>
#include <libxml/parser.h>
#include <libssh/libssh.h>
int main(void){
  static unsigned char buf[4096];
  AVIOContext *avio = avio_alloc_context(buf, sizeof buf, 0, NULL, NULL, NULL, NULL);
  av_version_info();
  mbedtls_version_get_number();
  struct smb2_context *c = smb2_init_context();
  sonicStream s = sonicCreateStream(48000, 1);
  sws_getContext(1,1,AV_PIX_FMT_YUV420P,1,1,AV_PIX_FMT_YUV420P,SWS_BILINEAR,0,0,0);
  dav1d_version();
  zlibVersion();
  xmlInitParser();
  ssh_init();
  ssh_finalize();
  xmlCleanupParser();
  sonicDestroyStream(s);
  smb2_destroy_context(c);
  return 0;
}'

for abi in "${ABIS[@]}"; do
  echo
  echo "############ PHASE 3: ABI $abi ############"
  export ABI="$abi"
  . "$BUILD/paths.sh"                       # re-derive OUT/TARGET/ABI_ASM for this abi
  mkdir -p "$OUT/lib/pkgconfig" "$OUT/include" "$OUT/bin"
  failed=0
  # mbedtls before libssh (libssh's mbedTLS backend consumes it); libxml2 before ffmpeg
  # (dash_demuxer's parser).  ffmpeg stays last: it is the only component that consumes
  # several others through pkgconf.
  for comp in sonic mbedtls libxml2 libsmb2 dav1d libssh ffmpeg; do
    run_step "$abi:$comp" "$comp.sh" || { failed=1; break; }
  done
  [ "$failed" = 1 ] && continue

  echo "  -- the proof: link everything through pkgconf --"
  T="$BLD/linktest-$abi"; mkdir -p "$T"
  printf '%s\n' "$LINKTEST" > "$T/t.c"
  MODS="libavformat libavcodec libswscale libavutil mbedtls libsmb2 zlib sonic dav1d libxml-2.0 libssh"
  CFL=$("$PKGCONFIG" --cflags $MODS 2>/dev/null)
  LIBS=$("$PKGCONFIG" --libs --static $MODS 2>/dev/null)
  if [ -z "$CFL" ]; then
    printf '  %-22s %s\n' "$abi:link" "FAILED — pkgconf gave no cflags, the fix regressed"
    note "$abi:link" FAILED; continue
  fi
  "$CC" --target="$TARGET" --sysroot="$SYSROOT" $LDTARGET -O2 -D_FORTIFY_SOURCE=2 \
    $CFL -o "$T/t.elf" "$T/t.c" $LIBS -lm -lpthread -ldl > "$T/log" 2>&1
  rc=$?
  if [ "$rc" = 0 ] && [ -f "$T/t.elf" ]; then
    printf '  %-22s ok: %s B  %s  %s\n' "$abi:link" "$(wc -c <"$T/t.elf")" \
      "$("$READELF" -h "$T/t.elf" | grep -m1 -i machine | sed 's/.*: //')" \
      "$("$READELF" -l "$T/t.elf" | grep -m1 -i interpreter | sed 's/.*\[\(.*\)\]/\1/')"
    note "$abi:link" ok
  else
    printf '  %-22s FAILED rc=%s\n' "$abi:link" "$rc"
    grep -iE "error|undefined" "$T/log" | head -4 | sed 's/^/      /'
    note "$abi:link" FAILED
  fi
done

echo
echo "############ SUMMARY ############"
for k in "${!RESULT[@]}"; do printf '  %-26s %s\n' "$k" "${RESULT[$k]}"; done | sort
echo
for abi in "${ABIS[@]}"; do
  printf '  %s: %s archives, %s .pc files in %s\n' "$abi" \
    "$(ls "$REPO/third_party/prebuilt/$abi/lib"/*.a 2>/dev/null | wc -l)" \
    "$(ls "$REPO/third_party/prebuilt/$abi/lib/pkgconfig"/*.pc 2>/dev/null | wc -l)" \
    "third_party/prebuilt/$abi/lib"
done
bad=0; for k in "${!RESULT[@]}"; do [ "${RESULT[$k]}" = "FAILED" ] && bad=$((bad+1)); done
echo
echo "clean-run verdict: $([ "$bad" = 0 ] && echo "ALL GREEN" || echo "$bad FAILED")"
