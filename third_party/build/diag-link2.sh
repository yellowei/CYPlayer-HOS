#!/usr/bin/env bash
# The exact link command make would run for ffmpeg_g — the ORDER of archives vs libs on it is
# the whole question (as-needed is positional).  Dry run; nothing is rebuilt.
set -uo pipefail
cd /home/yellowei/cybuild/native-build
make -n ffmpeg_g 2>&1 | tail -6
