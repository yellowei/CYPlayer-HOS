#!/usr/bin/env bash
# libxml2 2.12.10 — the XML parser behind FFmpeg's DASH/MPD demuxer (task 5.1).
# Nothing else in the tree parses XML; this exists so `dash_demuxer` can be built in.
#
# Untrusted-data rule: clone into its own new empty dir on the native fs; this script
# lives in the repo and passes the target as an argument.
set -uo pipefail
. "$(dirname "$0")/paths.sh"

TAG="v2.12.10"
D="$SRC/libxml2-2.12.10"
LOG="$BLD/libxml2-clone.log"

# Idempotent, same contract as get-mbedtls.sh: a populated dir here is this script's
# own previous fetch, so resuming a long clean run is safe.
if [ -e "$D" ] && [ -n "$(ls -A "$D" 2>/dev/null)" ]; then
  echo "  already fetched, skipping: $D"
  exit 0
fi
[ -e "$D" ] && { echo "FATAL: $D exists and is not this script's own fetch state — refusing"; exit 1; }

echo "=== clone (tag $TAG) ==="
cd "$BLD"   # run git from the build dir, never from inside the untrusted tree
git clone --depth 1 --branch "$TAG" https://github.com/GNOME/libxml2.git "$D" >"$LOG" 2>&1
rc=$?
tail -5 "$LOG" | sed 's/^/  /'
echo "  clone exit=$rc"
[ $rc -eq 0 ] || exit 1

echo
echo "=== what the build needs ==="
for f in CMakeLists.txt include/libxml/xmlversion.h.in libxml-2.0.pc.in; do
  printf '  %-40s %s\n' "$f" "$([ -e "$D/$f" ] && echo OK || echo MISSING)"
done
echo "  version: $(sed -n 's/^LIBXML_DOTTED_VERSION "\(.*\)"/\1/p' "$D/CMakeLists.txt" 2>/dev/null | head -1)"
echo "  pinned : $TAG @ $(git -C "$D" rev-parse HEAD 2>/dev/null)"
echo
echo "=== licence (MIT — no copyleft, same posture as the rest) ==="
head -3 "$D/Copyright" 2>/dev/null | sed 's/^/  /'
echo
echo "  source dir for the build: $D"
