#!/usr/bin/env bash
# Same test, both full paths: libm fixes exp, libmvec fixes the _ZGVbN2v_* vector-ABI symbols
# x265's C++ vectorization emits.  If this links, the configure fix is --extra-libs with both
# full paths (they land in the global EXTRALIBS, after the archives — where as-needed keeps them).
set -uo pipefail
ls -la /lib/x86_64-linux-gnu/libm.so.6 /lib/x86_64-linux-gnu/libmvec.so.1 2>&1 | head -4
cd /home/yellowei/cybuild/native-build
CMD=$(make -n ffmpeg_g 2>/dev/null | grep 'gcc .*-o ffmpeg_g' | tail -1)
[ -n "$CMD" ] || { echo "no link command found"; exit 1; }
eval "$CMD /lib/x86_64-linux-gnu/libm.so.6 /lib/x86_64-linux-gnu/libmvec.so.1" && echo "LINK-OK" || echo "LINK-FAIL"
