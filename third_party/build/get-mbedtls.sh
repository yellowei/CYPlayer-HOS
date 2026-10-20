#!/usr/bin/env bash
# mbedtls needs its `framework` git submodule and the GitHub tag tarball does not
# carry submodule content. Re-fetch as a real clone so the pinned framework commit
# comes with it — do NOT guess a framework branch.
#
# Untrusted-data rule: fresh clone into its own new empty dir on the native fs;
# this script lives in the repo and passes the target as an argument.
set -uo pipefail
. "$(dirname "$0")/paths.sh"

TAG="mbedtls-3.6.7"
D="$SRC/mbedtls-3.6.7"
LOG="$BLD/mbedtls-clone.log"

# Idempotent (2026-10-20).  A populated dir here means a PREVIOUS run of THIS script
# created it new and empty, so skipping is not "writing into someone else's directory" —
# the untrusted-data rule is about the extraction target and it still holds.  What this
# buys: a long clean run that gets reaped can be resumed instead of re-cleaned from zero.
if [ -e "$D" ] && [ -n "$(ls -A "$D" 2>/dev/null)" ]; then
  echo "  already fetched, skipping: $D"
  exit 0
fi
[ -e "$D" ] && { echo "FATAL: $D exists and is not this script's own fetch state — refusing"; exit 1; }

echo "=== clone (tag $TAG, with submodules) ==="
cd "$BLD"   # run git from the build dir, never from inside the untrusted tree
git clone --branch "$TAG" --recurse-submodules \
    https://github.com/Mbed-TLS/mbedtls.git "$D" >"$LOG" 2>&1
rc=$?
tail -5 "$LOG" | sed 's/^/  /'
echo "  clone exit=$rc"
[ $rc -eq 0 ] || { echo "  --- falling back: clone then submodule update ---"
  git clone --branch "$TAG" https://github.com/Mbed-TLS/mbedtls.git "$D" >>"$LOG" 2>&1 || exit 1
  git -C "$D" submodule update --init --recursive >>"$LOG" 2>&1 || exit 1
  echo "  fallback ok"
}

echo
echo "=== the thing CMake hard-failed on ==="
for f in framework/CMakeLists.txt framework/scripts/mbedtls_framework/config_common.py \
         scripts/framework_scripts_path.py include/mbedtls/mbedtls_config.h; do
  printf '  %-58s %s\n' "$f" "$([ -e "$D/$f" ] && echo OK || echo MISSING)"
done
echo
echo "=== pinned framework commit (from the parent tree, not guessed) ==="
git -C "$D" submodule status | sed 's/^/  /'
echo "  version: $(grep -m1 'MBEDTLS_VERSION_STRING ' "$D/include/mbedtls/build_info.h" 2>/dev/null)"

echo
echo "=== can config.py actually import now? (the thing that just failed) ==="
cd "$BLD" && python3 -I "$D/scripts/config.py" -f "$D/include/mbedtls/mbedtls_config.h" \
    get MBEDTLS_CTR_DRBG_USE_128_BIT_KEY 2>&1 | head -3 | sed 's/^/  /'
echo "  exit=$?"

echo
echo "=== licence file (design D12: dual, we take the Apache-2.0 side) ==="
head -3 "$D/LICENSE" 2>/dev/null | sed 's/^/  /'
echo
echo "  source dir for the build: $D"
