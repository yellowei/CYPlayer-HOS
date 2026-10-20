#!/usr/bin/env bash
# FFmpeg 7.1.5 — download, verify, extract, then answer the question the web
# search could not: what does configure ACTUALLY require for libsmb2?
#
# Untrusted-data rule: archive in its own new dir, extracted into its own new dir,
# this script lives in the repo and passes paths as arguments.
set -uo pipefail
. "$(dirname "$0")/paths.sh"

V="7.1.5"
DL="$NATIVE/dl-ffmpeg"
EX="$NATIVE/src/ffmpeg-$V"
F="ffmpeg-$V.tar.xz"

# Idempotent (2026-10-20) — same reasoning as get-mbedtls.sh: both dirs are this script's
# own state from a previous run, so skipping preserves the untrusted-data rule and makes a
# long clean run resumable.  Skip only on a COMPLETE prior fetch (extracted tree + tarball);
# a half-state still hard-fails rather than being written into.
if [ -n "$(ls -A "$EX" 2>/dev/null)" ] && [ -s "$DL/$F" ]; then
  echo "  already fetched, skipping: $EX"
  exit 0
fi
for d in "$DL" "$EX"; do
  [ -e "$d" ] && [ -n "$(ls -A "$d" 2>/dev/null)" ] && { echo "FATAL: $d exists and is not a complete prior fetch — refusing"; exit 1; }
  mkdir -p "$d"
done

echo "=== download ==="
curl -fsSL --retry 3 -o "$DL/$F" "https://ffmpeg.org/releases/$F" || exit 1
ls -l "$DL/$F" | sed 's/^/  /'

echo "-- sha256 --"
if curl -fsSL --retry 3 -o "$DL/$F.sha256" "https://ffmpeg.org/releases/$F.sha256" 2>/dev/null; then
  want=$(tr -d ' \t\r\n' < "$DL/$F.sha256" | cut -c1-64)
  got=$(sha256sum "$DL/$F" | cut -d' ' -f1)
  echo "  want: $want"
  echo "  got : $got"
  [ "$want" = "$got" ] && echo "  MATCH" || echo "  MISMATCH — do not use"
else
  echo "  no .sha256 published at that URL"
fi

echo
echo "=== extract ==="
tar -xJf "$DL/$F" -C "$EX" --strip-components=1 || exit 1
echo "  top:"; ls "$EX" | head -12 | sed 's/^/    /'
echo "  version: $(grep -m1 'FFmpeg_VERSION' "$EX/Makefile" 2>/dev/null)"

echo
echo "=== THE QUESTION: what does configure require for libsmb2? ==="
grep -n "libsmb2\|libsmbclient" "$EX/configure" | head -25 | sed 's/^/  /'

echo
echo "=== the smbp / smb protocol entries ==="
grep -nE '^(smb|smbp)[a-z_]*_deps=' "$EX/configure" | sed 's/^/  /'
grep -nE '"(smb|smbp)" ' "$EX/configure" | head -6 | sed 's/^/  /'
grep -nE 'smbp?[a-z_]*_protocol_(deps|exclude)' "$EX/configure" | sed 's/^/  /'

echo
echo "=== the source file that implements it ==="
ls "$EX/libavformat" | grep -iE 'smb' | sed 's/^/  /'
for f in "$EX"/libavformat/*smb*; do
  [ -f "$f" ] && { echo "  --- $f"; grep -nE '#include|smb2_init|smb2_connect|smb2_open|pkg-config' "$f" | head -8 | sed 's/^/      /'; }
done

echo
echo "=== what pkg-config module name does it ask for? (verbatim lines) ==="
grep -nE 'require_pkg_config[^#]*smb' "$EX/configure" | sed 's/^/  /'

echo
echo "=== and what .pc file does libsmb2 actually install? ==="
echo "  (check against the tag we pick — this is the thing that must match)"

echo
echo "  source dir for the build: $EX"
