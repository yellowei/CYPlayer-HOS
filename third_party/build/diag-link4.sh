#!/usr/bin/env bash
# Confirm the real mechanism: the aarch64 -L on the line (from the cross zlib.pc) poisons -lm —
# ld finds the aarch64 libm.so, skips it as incompatible, and native libm never lands on the
# line, so exp resolves only via transitive DT_NEEDED -> "DSO missing from command line".
# A FULL PATH to native libm bypasses the search entirely.  Append it and link.
set -uo pipefail
cd /home/yellowei/cybuild/native-build
CMD=$(make -n ffmpeg_g 2>/dev/null | grep 'gcc .*-o ffmpeg_g' | tail -1)
[ -n "$CMD" ] || { echo "no link command found"; exit 1; }
eval "$CMD /lib/x86_64-linux-gnu/libm.so.6" && echo "LINK-OK" || echo "LINK-FAIL"
