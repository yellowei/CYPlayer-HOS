#!/usr/bin/env bash
# libssh 0.11.5 — the SFTP transport behind FFmpeg's sftp:// protocol (task 5.1).
# Crypto backend: mbedTLS (already in the tree for https).  Deliberately NOT a second
# TLS stack: OpenSSL would add ~2 MB of duplicated crypto to the delivered .so for a
# protocol whose only job is moving bytes over SSH.
#
# Fetch path: the GitLab release TARBALL first.  Reason is measured, not taste: the
# GitHub mirror's clone died twice on this box with "GnuTLS recv error (-110)" while the
# GitLab tarball came down in one shot.  Git clone stays as the fallback so the pin is
# still a pin (tag -> same commit either way).
#
# Untrusted-data rule: extract into its own new empty dir on the native fs.
set -uo pipefail
. "$(dirname "$0")/paths.sh"

TAG="libssh-0.11.5"
D="$SRC/libssh-0.11.5"
URL="https://gitlab.com/libssh/libssh-mirror/-/archive/$TAG/libssh-mirror-$TAG.tar.gz"
LOG="$BLD/libssh-fetch.log"

if [ -e "$D" ] && [ -n "$(ls -A "$D" 2>/dev/null)" ]; then
  echo "  already fetched, skipping: $D"
  exit 0
fi
[ -e "$D" ] && { echo "FATAL: $D exists and is not this script's own fetch state — refusing"; exit 1; }

echo "=== tarball ($TAG) ==="
curl -sSL --max-time 120 -o "$BLD/libssh-$TAG.tar.gz" "$URL" >"$LOG" 2>&1
rc=$?
if [ $rc -eq 0 ] && tar tzf "$BLD/libssh-$TAG.tar.gz" >/dev/null 2>&1; then
  mkdir -p "$D"
  tar xzf "$BLD/libssh-$TAG.tar.gz" -C "$D" --strip-components=1
  echo "  tarball ok: $(du -sh "$D" | cut -f1)"
else
  echo "  tarball failed (rc=$rc) — falling back to a git clone of the GitHub mirror"
  rm -rf "$D"
  cd "$BLD" && git clone --depth 1 --branch "$TAG" https://github.com/libssh/libssh-mirror.git "$D" >>"$LOG" 2>&1
  rc=$?
  tail -5 "$LOG" | sed 's/^/  /'
  [ $rc -eq 0 ] || { echo "FATAL: both fetch paths failed"; exit 1; }
fi

echo
echo "=== what the build needs ==="
for f in CMakeLists.txt src/sftp.c src/libmbedcrypto.c; do
  printf '  %-48s %s\n' "$f" "$([ -e "$D/$f" ] && echo OK || echo MISSING)"
done
echo "  version: $(sed -n 's/^project(libssh VERSION \([^ ]*\).*/libssh \1/p' "$D/CMakeLists.txt" 2>/dev/null)"
echo
echo "=== licence (LGPL-2.1 — statically linked; recorded in the third-party list) ==="
head -3 "$D/COPYING" 2>/dev/null | sed 's/^/  /'
echo
echo "  source dir for the build: $D"
