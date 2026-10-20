#!/usr/bin/env bash
# The five-component proof, standalone.  Same C as build-all.sh's LINKTEST block — kept
# in sync by hand, so change both or neither.
#
# Why a standalone copy: build-all.sh only runs the proof at the end of a full per-ABI
# build, and on this box that is ~15 min per ABI.  Being able to re-run JUST the proof is
# what makes "fix one thing, prove it" cheap — which matters because the harness reaps
# long background runs on this host (≈2 GB free, one process holding 46 GB).
#
# `set -uo pipefail` WITHOUT -e, matching build-all.sh: this script's job is to report a
# failure with its real exit code, and -e would turn the first non-zero probe into a
# silent death.  That exact mistake cost four clean runs elsewhere.
set -uo pipefail
. "$(dirname "$0")/paths.sh"

T="$BLD/linktest-$ABI"
mkdir -p "$T"

# NB: smb2/smb2.h MUST come before smb2/libsmb2.h — the public header is not
# self-contained (it uses size_t / time_t / uint8_t / SMB2_GUID_SIZE / smb2_lease_key
# without including stddef, time, stdint or smb2/smb2.h, where the last two live).
# Its own sources compile because they include those first.  The bridge must do the same.
cat > "$T/t.c" <<'EOF'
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
#include <zlib.h>
int main(void){
  static unsigned char buf[4096];
  AVIOContext *avio = avio_alloc_context(buf, sizeof buf, 0, NULL, NULL, NULL, NULL);
  av_version_info();
  mbedtls_version_get_number();
  struct smb2_context *c = smb2_init_context();
  sonicStream s = sonicCreateStream(48000, 1);
  sws_getContext(1,1,AV_PIX_FMT_YUV420P,1,1,AV_PIX_FMT_YUV420P,SWS_BILINEAR,0,0,0);
  zlibVersion();
  sonicDestroyStream(s);
  smb2_destroy_context(c);
  return 0;
}
EOF

# The whole point: every component is discovered through pkgconf.  Nothing here is
# hardcoded — if the pkgconf env-var fix regresses, CFL comes back empty and this dies.
MODS="libavformat libavcodec libswscale libavutil mbedtls libsmb2 zlib sonic"
CFL=$("$PKGCONFIG" --cflags $MODS)
LIBS=$("$PKGCONFIG" --libs --static $MODS)

echo "=== $ABI ==="
echo "  target  : $TARGET"
echo "  cflags  : ${CFL:-<EMPTY — the fix regressed>}"
echo "  libs    : ${LIBS:-<EMPTY — the fix regressed>}"
[ -n "$CFL" ]  || { echo "FATAL: pkgconf gave no cflags";  exit 1; }
[ -n "$LIBS" ] || { echo "FATAL: pkgconf gave no libs";    exit 1; }

"$CC" --target="$TARGET" --sysroot="$SYSROOT" $LDTARGET -O2 -D_FORTIFY_SOURCE=2 \
  $CFL -o "$T/t.elf" "$T/t.c" $LIBS -lm -lpthread -ldl > "$T/log" 2>&1
rc=$?
[ "$rc" = 0 ] || { echo "  link FAILED rc=$rc"; grep -iE "error|undefined|cannot" "$T/log" | head -6 | sed 's/^/    /'; exit "$rc"; }

echo "  link ok"
"$READELF" -h "$T/t.elf" 2>/dev/null | grep -iE 'Class|Machine|Entry' | tr -s ' ' | sed 's/^/  /'
"$READELF" -l "$T/t.elf" 2>/dev/null | grep -i interpreter | sed 's/^/  /'
"$READELF" -p .note.ohos.ident "$T/t.elf" 2>/dev/null | head -3 | sed 's/^/  /'
echo "  size    : $(wc -c <"$T/t.elf") B"
echo "  symbols : $("$NM" "$T/t.elf" 2>/dev/null | wc -l)"
