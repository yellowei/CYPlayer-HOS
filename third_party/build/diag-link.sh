#!/usr/bin/env bash
# What link flags does the native build's config.mak actually carry?  The failing link is
# make's, not configure's, so config.log will not show the command — but EXTRALIBS/LDFLAGS
# in config.mak are exactly what make feeds to gcc for ffmpeg_g.  Read-only.
set -uo pipefail
B=/home/yellowei/cybuild/native-build
echo "== config.mak link flags =="
grep -E '^(EXTRALIBS|LDFLAGS|EXTRALIBS-)=' "$B/config.mak"
echo "== does config.mak mention -lm anywhere =="
grep -n -- '-lm' "$B/config.mak" | head -10
echo "== the pkg-config results configure recorded =="
grep -n -i 'pkg-config\|pkg_config' "$B/ffbuild/config.log" | tail -15
