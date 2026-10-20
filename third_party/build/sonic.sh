#!/usr/bin/env bash
# sonic — single .c/.h, no build system worth the name. Cheapest full end-to-end
# test of the cross-compile chain before pointing it at something real.
#
# Untrusted-data rule: the download lives in its own dir on the native fs; this
# script lives in the repo tree and passes paths as arguments.
set -euo pipefail
. "$(dirname "$0")/paths.sh"

NAME="sonic"
D="$SRC/$NAME"
B="$BLD/$NAME-$ABI"
# PINNED (2026-10-20).  It used to fetch refs/heads/master, which made sonic the one
# component that broke task 1.1's reproducibility bar — libsmb2 and mbedtls are both
# pinned to tags.  The commit below is what master was at when the current archive was
# built, and its tree diffs byte-identical against it, so libsonic.a is its product.
PIN="b93885dcb70aae50c6f76b0fe4e0868f029a077e"
PIN_SHA256="b76d832649306b53e716c271014c0b8f89f6bcefc43e5068a2eca3cf1946324c"
TARBALL_URL="https://codeload.github.com/waywardgeek/sonic/tar.gz/$PIN"

mkdir -p "$D" "$B"

echo "=== fetch (pinned to $PIN) ==="
if [ -f "$D/sonic.c" ]; then
  echo "  already there"
else
  if curl -sSL --max-time 180 -o "$B/$NAME.tar.gz" "$TARBALL_URL" && [ -s "$B/$NAME.tar.gz" ]; then
    GOT=$(sha256sum "$B/$NAME.tar.gz" | awk '{print $1}')
    if [ "$GOT" != "$PIN_SHA256" ]; then
      echo "FATAL: tarball sha256 mismatch — got $GOT, pinned $PIN_SHA256"
      echo "       upstream moved; re-verify the pin, do not just update it"
      exit 1
    fi
    echo "  sha256 verified against the pin"
    tar xzf "$B/$NAME.tar.gz" -C "$D" --strip-components=1
  else
    echo "FATAL: fetch failed and there is no fallback — a silent clone of master"
    echo "       would defeat the pin"
    exit 1
  fi
fi
[ -f "$D/sonic.c" ] || { echo "FATAL: sonic.c not found in $D"; ls -la "$D"; exit 1; }

echo "  files: $(ls "$D" | tr '\n' ' ')"
echo "  license header:"
head -8 "$D/sonic.c" | sed 's/^/    /'

echo
echo "=== compile (cross, Linux-host clang, no interop) ==="
"$CC" --target="$TARGET" --sysroot="$SYSROOT" $LDTARGET $XFLAGS -c -o "$B/sonic.o" "$D/sonic.c"
echo "  ok"

echo
echo "=== install into prebuilt ==="
"$AR" rcs "$OUT/lib/libsonic.a" "$B/sonic.o"
"$RANLIB" "$OUT/lib/libsonic.a"
cp "$D/sonic.h" "$OUT/include/"
ls -l "$OUT/lib/libsonic.a" "$OUT/include/sonic.h" | sed 's/^/  /'

# sonic ships no build system, so it ships no .pc — but the delivered .so build must
# find it the same way it finds everything else, and a one-command build must not
# depend on someone remembering `-lsonic`.  Generated, not hand-placed.
# Version is the pinned commit because upstream has no version string at all.
cat > "$OUT/lib/pkgconfig/sonic.pc" <<EOF
prefix=$OUT
exec_prefix=\${prefix}
libdir=\${exec_prefix}/lib
includedir=\${prefix}/include

Name: sonic
Description: fast non-scalable speech time-scale modification (Apache-2.0)
Version: 0+pin${PIN:0:7}
Requires:
Libs: -L\${libdir} -lsonic
Cflags: -I\${includedir}
EOF
echo "  wrote sonic.pc"

echo
echo "=== verify: really aarch64, and exports what our native code will call ==="
"$READELF" -h "$B/sonic.o" 2>/dev/null | grep -iE 'machine|class' | tr -s ' ' | sed 's/^/  /'
"$NM" "$OUT/lib/libsonic.a" 2>&1 | grep -E ' T ' | sed -n '1,15p' | sed 's/^/  /'

echo
echo "=== license file to carry into the third-party list (task 5.x) ==="
find "$D" -maxdepth 1 \( -iname 'LICENSE*' -o -iname 'COPYING*' -o -iname 'README*' \) | sed 's/^/  /'
