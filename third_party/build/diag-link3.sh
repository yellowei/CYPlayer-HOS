#!/usr/bin/env bash
# Confirm the mechanism: take make's exact ffmpeg_g link command, move --no-as-needed to sit
# AFTER --as-needed (where --extra-ldflags cannot reach), and run it.  If it links, the fix is
# whatever configure option appends flags after LDFLAGS for executables — check #2.
set -uo pipefail
cd /home/yellowei/cybuild/native-build

echo "== #1: manual link with the flag reordered =="
CMD=$(make -n ffmpeg_g 2>/dev/null | grep 'gcc .*-o ffmpeg_g' | tail -1)
[ -n "$CMD" ] || { echo "no link command found"; exit 1; }
CMD2=$(echo "$CMD" | sed 's/-Wl,--no-as-needed  -Wl,--as-needed/-Wl,--as-needed -Wl,--no-as-needed/')
eval "$CMD2" && echo "LINK-OK" || echo "LINK-FAIL"

echo "== #2: where does configure put ldexeflags? =="
grep -n 'ldexeflags\|LDEXEFFLAGS' src/configure | head -10
