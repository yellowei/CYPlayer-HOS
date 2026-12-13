#!/usr/bin/env bash
# FFmpeg 7.1.5 — the last component of task 1.1, and the only one on this box that
# nobody has ever built for OHOS with this clang.
#
# License posture is DECIDED (design.md D12, re-verified 2026-10-20 from primary
# source): NO --enable-gpl.  x264 stays out — it is an ENCODER (libx264_encoder_deps),
# this project does not encode, and playing an x264-encoded file uses FFmpeg's NATIVE
# H.264 decoder (h264_decoder_select lists only internal components, no _deps).
# --enable-version3 is NOT optional though: mbedtls sits in
# EXTERNAL_LIBRARY_VERSION3_LIST, so configure forces it and FFmpeg lands on LGPL-3.
#
# Out-of-tree build, source passed as an argument (untrusted-data rule: the extracted
# archive keeps its own directory; this script lives in the repo).
set -uo pipefail
. "$(dirname "$0")/paths.sh"

VER="7.1.5"
S="$SRC/ffmpeg-$VER"
B="$BLD/ffmpeg-$VER-$ABI"
JOBS=4                                   # host has ~8 GB commit headroom; do not get greedy

# --configure-only is OURS, not configure's.  Consume it here so it never reaches
# the configure command line (it would be an unknown option and kill the run).
CONFIGURE_ONLY=0
EXTRA=()
for a in "$@"; do
  if [ "$a" = "--configure-only" ]; then CONFIGURE_ONLY=1; else EXTRA+=("$a"); fi
done

[ -d "$S" ] || { echo "FATAL: no source at $S"; exit 1; }
mkdir -p "$B"

echo "=== preflight: things configure will silently degrade on ==="
printf "  host cc (for host tools): %s\n" "${HOSTCC:-$(command -v gcc || echo MISSING)}"
printf "  make                    : %s\n" "$(command -v make || echo MISSING)"
printf "  pkg-config              : $PKGCONFIG"
printf "  -> %s\n" "$("$PKGCONFIG" --version 2>&1 | head -1)"
printf "  zlib.pc in sysroot      : %s\n" "$(find "$SYSROOT" -name zlib.pc 2>/dev/null | head -1 || true)"
printf "  libxml-2.0.pc (DASH)    : %s\n" "$([ -f "$OUT/lib/pkgconfig/libxml-2.0.pc" ] && echo present || echo MISSING)"
printf "  libssh.pc (sftp)        : %s\n" "$([ -f "$OUT/lib/pkgconfig/libssh.pc" ] && echo present || echo MISSING)"
printf "  PKG_CONFIG_PATH         : $PKG_CONFIG_PATH"
printf "  system include filter   : $PKG_CONFIG_SYSTEM_INCLUDE_PATH\n"

# The sysroot SHIPS zlib (1.3.1, real aarch64 .so, SONAME libz.so, symbols present)
# but ships no pkgconfig dir at all, so FFmpeg's pkg-config probe would silently drop
# it — and that costs Matroska zlib header compression, which is a default in
# mkvmerge.  Generate the .pc rather than hand-placing one: task 1.1's bar is a
# one-command build in a clean environment.
ZV=$(sed -n 's/^#define ZLIB_VERSION "\([^"]*\)".*/\1/p' "$SYSROOT/usr/include/zlib.h" 2>/dev/null | head -1)
ZLIB_ABI_DIR="$SYSROOT/usr/lib/$TARGET"
if [ -n "$ZV" ] && [ -e "$ZLIB_ABI_DIR/libz.so" ]; then
  echo "  -> generating zlib.pc for zlib $ZV at $ZLIB_ABI_DIR"
  cat > "$OUT/lib/pkgconfig/zlib.pc" <<EOF
prefix=$SYSROOT/usr
exec_prefix=\${prefix}
libdir=\${exec_prefix}/lib/$TARGET
includedir=\${prefix}/include

Name: zlib
Description: zlib compression library (OHOS sysroot)
Version: $ZV
Requires:
Libs: -L\${libdir} -lz
Cflags: -I\${includedir}
EOF
else
  echo "  -> no zlib to write a .pc for ($ZV / $ZLIB_ABI_DIR) — zlib stays off"
fi
echo

# --- fftools patch (task 2.8) — scripted, because task 1.1's bar is a clean-environment
# one-command build, and this edit is load-bearing for it:
#
# Reset the per-run statics at the end of ffmpeg_cleanup.  7.x fftools was rewritten for
# ONE-SHOT execution: the arrays are freed but the counters that index them
# (nb_input_files, nb_output_files, nb_filtergraphs, nb_decoders) are file-scope
# initializers that nothing resets, so a SECOND ffmpeg_main in the same process grows a
# fresh array from a stale count and walks garbage slots.  Repeated calls under one lock
# are the contract (the source project's README; specs/protocol-support 并发安全), so the
# reset goes here.  The signal statics join the reset for the same reason: a run that took
# a SIGTERM would poison the next run's exit code.
#
# NO rename this time: fftools keeps its `main`, and ffmain.c calls it as a library
# function (hidden visibility, static link inside the delivered .so — the binary links
# natively and stays a real CLI).  The spec says "等价于源项目 ffmpeg_main(argc, argv)" —
# equivalence of behavior, not of symbol name; the source project's name was itself a
# patch.  (An earlier revision renamed main->ffmpeg_main; that left the binary link with
# no entry point and needed a prototype for -Werror — two extra moving parts for a name.)
#
# Idempotent: the grep guard matches only the inserted lines (the file-scope initializers
# use wide alignment).  The source tree is SHARED across abis — the patch runs once.
echo "=== fftools patch (task 2.8) ==="
grep -q 'CYPLAYER-HOS' "$S/fftools/ffmpeg.c" || sed -i '/^    avformat_network_deinit();$/a\    nb_input_files = 0;   \/* CYPLAYER-HOS task 2.8: fftools assumes one-shot runs; this library calls main() repeatedly under a lock *\/\n    nb_output_files = 0;\n    nb_filtergraphs = 0;\n    nb_decoders = 0;\n    received_sigterm = 0;\n    received_nb_signals = 0;\n    atomic_store(\&transcode_init_done, 0);\n    ffmpeg_exited = 0;\n    copy_ts_first_pts = AV_NOPTS_VALUE;' "$S/fftools/ffmpeg.c"
grep -q 'CYPLAYER-HOS' "$S/fftools/ffmpeg.c" || { echo "FATAL: the statics reset did not take"; exit 1; }
echo "  reset present"
echo

echo "=== configure ==="
# -fvisibility=hidden is not cosmetic here, and it was measured, not assumed: without it
# the final .so link dies with "relocation R_AARCH64_ADR_PREL_PG_HI21 cannot be used
# against symbol 'ff_tx_tab_1024_float'".  CFLAGS already carried -fPIC (checked in
# ffbuild/config.mak), so lld's "recompile with -fPIC" advice is a red herring — the real
# condition is that a PC-relative reference to a PREEMPTIBLE (default-visibility) symbol
# must go through the GOT, and FFmpeg's aarch64 asm uses adrp+add directly.  Confirmed on
# the rebuilt archive with llvm-readelf: ff_tx_tab_1024_float is now `GLOBAL HIDDEN`
# (it was DEFAULT before).  Note llvm-nm CANNOT show this — it reports binding, and
# visibility is a separate field (st_other); use readelf.  There is NO --enable-visibility
# in FFmpeg 7.1.5 (removed around 4.x); extra-cflags is how it is done now.  Harmless for
# us: nothing outside the delivered .so links against FFmpeg symbols; ArkTS reaches it
# through NAPI.
#
# Attribution caveat, stated plainly: the whole-archive narrowing (see CMakeLists.txt) and
# this flag landed in the same run, so which of the two the link needed is UNTESTED.  Both
# are right on their own merits — whole-archive for the registration tables, hidden
# visibility for a delivered .so with no external consumers of FFmpeg's symbols — but do
# not read this comment as "this flag alone fixes it".
#
# --enable-ffmpeg (task 2.8) re-enables exactly one program after --disable-programs, and
# it is not here for its binary — it is here so make compiles the fftools objects
# (configure gates the whole fftools directory behind CONFIG_FFMPEG).  The binary lands in
# $OUT/bin as a side effect; the archive we actually ship is built from the objects below.
# The fftools patch above must be applied BEFORE configure runs.
( cd "$B" && "$S/configure" \
    --enable-cross-compile \
    --target-os=linux \
    --arch="$ABI_ARCH" \
    --cpu=generic \
    --cross-prefix= \
    --cc="$CC --target=$TARGET" \
    --cxx="$CXX --target=$TARGET" \
    --ar="$AR" --ranlib="$RANLIB" --nm="$NM" --strip="$STRIP" \
    --pkg-config="$PKGCONFIG" \
    --sysroot="$SYSROOT" \
    --prefix="$OUT" \
    --disable-vulkan \
    --enable-static --disable-shared \
    --enable-pic \
    --pkg-config-flags=--static \
    --enable-version3 \
    --enable-mbedtls \
    ${ABI_ASM} \
    --enable-zlib \
    --enable-libdav1d \
    --enable-libxml2 \
    --enable-libssh \
    --enable-protocol=ftp,libssh \
    --enable-optimizations --disable-debug \
    --disable-doc --disable-programs --enable-ffmpeg \
    --extra-cflags=-fvisibility=hidden \
    --extra-ldflags="-fuse-ld=lld" \
    --optflags="-O2 -D_FORTIFY_SOURCE=2" \
    ${EXTRA[@]+"${EXTRA[@]}"} > "$B/configure.log" 2>&1 )
RC=$?
tail -45 "$B/configure.log" | sed 's/^/  /'
echo "  configure exit=$RC"
[ "$RC" = "0" ] || exit "$RC"

# Task 2.1 of dav1d-av1: --enable-libdav1d can DEGRADE SILENTLY.  If dav1d.pc is not in
# PKG_CONFIG_PATH, configure prints "libdav1d not found" near the top of a 400-line log and
# carries on — and the package ships with the hwaccel-only AV1 wrapper again, which is
# exactly the hole this change exists to close.  Assert the decision, do not read the log.
if ! grep -qE '^#define CONFIG_LIBDAV1D 1$' "$B/config.h"; then
  echo "FATAL: CONFIG_LIBDAV1D is not 1 — dav1d was NOT found by configure."
  echo "       pkgconf says: $("$PKGCONFIG" --libs --static dav1d 2>&1)"
  echo "       expected dav1d.pc under: $OUT/lib/pkgconfig"
  exit 1
fi
echo "  CONFIG_LIBDAV1D=1 (dav1d found)"
echo

# Task 5.1 — same silent-degradation hazard, two more libraries: --enable-libxml2 and
# --enable-libssh print a one-line "not found" in a 400-line configure log and carry on,
# leaving dash_demuxer / libssh_protocol at 0.  Assert the DECISION, never read the log.
# The component macros live in config_components.h since 6.x; the library ones in config.h.
# NB the SFTP protocol's COMPONENT name is `libssh_protocol` (configure:3825) — there is
# no `sftp_protocol` to enable, which is why `--enable-protocol=sftp` silently matched
# nothing and the first version of this assertion failed on a build that was already right.
miss=""
for probe in "config.h:CONFIG_LIBXML2" "config.h:CONFIG_LIBSSH" \
             "config_components.h:CONFIG_DASH_DEMUXER" \
             "config_components.h:CONFIG_LIBSSH_PROTOCOL" \
             "config_components.h:CONFIG_FTP_PROTOCOL"; do
  f="${probe%%:*}"; m="${probe##*:}"
  grep -qE "^#define $m 1\$" "$B/$f" || miss="$miss $m"
done
if [ -n "$miss" ]; then
  echo "FATAL: configure did NOT enable:$miss"
  echo "       pkgconf says: libxml-2.0=[$("$PKGCONFIG" --modversion libxml-2.0 2>&1)] libssh=[$("$PKGCONFIG" --modversion libssh 2>&1)]"
  exit 1
fi
echo "  CONFIG_LIBXML2=1 CONFIG_LIBSSH=1 CONFIG_DASH_DEMUXER=1 CONFIG_LIBSSH_PROTOCOL=1 CONFIG_FTP_PROTOCOL=1"
echo

echo "=== what it DECIDED — the lines that matter ==="
CFG="$B/config.log"
echo "  license:"
grep -iE "^  License:|external libraries" "$B/config.h" >/dev/null 2>&1
grep -nE "CONFIG_GPL|CONFIG_VERSION3|CONFIG_LGPL" "$B/config.h" 2>/dev/null | sed 's/^/    /'
echo "  the components we care about (1 = built in):"
# Component macros moved to config_components.h in 6.x; library macros stay in config.h.
# Read both, and report the VALUE honestly (a 0 here is a fact, not a formatting bug).
cfgval() {
  v=$(grep -hE "^#define CONFIG_$1 1\$" "$B/config.h" "$B/config_components.h" 2>/dev/null | head -1 | awk '{print $3}')
  [ -n "$v" ] || v=$(grep -hE "^#define CONFIG_$1 " "$B/config.h" "$B/config_components.h" 2>/dev/null | head -1 | awk '{print $3}')
  printf '%s' "${v:-absent}"
}
for c in MBEDTLS ZLIB LIBDAV1D LIBXML2 LIBSSH H264_DECODER HEVC_DECODER AV1_DECODER \
         AAC_DECODER MP3_DECODER ASS_DECODER WEBVTT_DECODER MOV_DEMUXER MATROSKA_DEMUXER \
         HLS_DEMUXER MPEGTS_DEMUXER DASH_DEMUXER RTMP_PROTOCOL FTP_PROTOCOL LIBSSH_PROTOCOL \
         HTTPS_PROTOCOL TLS_PROTOCOL; do
  printf "    %-22s %s\n" "$c" "$(cfgval "$c")"
done
echo "  external libs pkgconf found:"
grep -iE "External libraries:" -A 12 "$B/config.log" 2>/dev/null | head -14 | sed 's/^/    /'
echo

if [ "$CONFIGURE_ONLY" = "1" ]; then
  echo "  (--configure-only: stopping here)"
  exit 0
fi

# Full output goes to a file and we tail the FILE — piping make straight into tail
# is what made the last run report "exit 0" while it had actually died in libavcodec.
echo "=== build (-j$JOBS) ==="
make -C "$B" -j"$JOBS" > "$B/build.log" 2>&1
MK=$?
tail -20 "$B/build.log" | sed 's/^/  /'
echo "  build exit=$MK"
[ "$MK" = "0" ] || { echo "FATAL: build failed — full log at $B/build.log"; exit "$MK"; }
echo
echo "=== install into the repo ==="
make -C "$B" install > "$B/install.log" 2>&1
IN=$?
tail -12 "$B/install.log" | sed 's/^/  /'
echo "  install exit=$IN"
[ "$IN" = "0" ] || { echo "FATAL: install failed — full log at $B/install.log"; exit "$IN"; }
echo

# The fftools archive (task 2.8) — this is what the delivered .so links for the command
# entry.  The objects exist only because configure got --enable-ffmpeg (see the note at
# the configure block).  Plain archive, NOT whole-archived at link time: ffmain.c
# references main, which pulls ffmpeg.o, which pulls the rest through its own call
# graph — no generated registration table lives in fftools.  The bin/ffmpeg binary that
# install drops is the same objects plus the real entry point — a working CLI for free.
echo "=== fftools archive (task 2.8) ==="
ls "$B"/fftools/*.o >/dev/null 2>&1 || { echo "FATAL: no fftools objects in $B — configure did not enable the ffmpeg program"; exit 1; }
"$AR" rcs "$OUT/lib/libfftools.a" "$B"/fftools/*.o
"$RANLIB" "$OUT/lib/libfftools.a"
ls -l "$OUT/lib/libfftools.a" | sed 's/^/  /'
hit=$("$NM" "$OUT/lib/libfftools.a" 2>/dev/null | grep -E " T main$" || true)
echo "  main (the entry ffmain.c calls) in the archive: ${hit:-MISSING}"
echo

echo "=== what landed ==="
ls -l "$OUT/lib"/lib*.a 2>/dev/null | sed 's/^/  /'
echo "  pkgconfig:"; ls "$OUT/lib/pkgconfig" 2>/dev/null | sed 's/^/    /'
echo
echo "=== verify: really aarch64, and the symbols the bridge will call ==="
"$READELF" -h "$OUT/lib/libavcodec.a" 2>/dev/null | grep -iE 'Class|Machine' | tr -s ' ' | sed 's/^/  /'
for s in av_version_info avformat_open_input avio_alloc_context av_read_frame \
         avcodec_open2 avcodec_send_packet avcodec_receive_frame sws_scale \
         av_dict_get av_get_pix_fmt_name main ff_libdav1d_decoder; do
  # `|| true` is load-bearing: no-match grep returns 1, the assignment inherits it, and
  # `set -euo pipefail` then kills the script — on a check whose whole job is to REPORT
  # a miss.  Same landmine that ended the libsmb2 runs; it is here too.
  # decoders are DATA (a const FFCodec struct), not functions — `ff_libdav1d_decoder` is
  # `D`, so the match must accept data symbols.  The first version of this check grepped
  # ` T ` only and reported MISSING for a symbol that was right there (2026-12-05).
  hit=$("$NM" "$OUT/lib"/lib*.a 2>/dev/null | grep -E " [TtDdRrBb] $s\$" | head -1 || true)
  if [ -n "$hit" ]; then mark=present; else mark=MISSING; fi
  printf '  %-26s %s\n' "$s" "$mark"
done
echo
echo "=== and does pkgconf now answer for ffmpeg too? (the whole point of the fix) ==="
for m in libavformat libavcodec libavutil libswscale mbedtls libsmb2 dav1d; do
  printf "  %-13s cflags=[%s]\n" "$m" "$("$PKGCONFIG" --cflags "$m" 2>&1)"
done
