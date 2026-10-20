#!/usr/bin/env bash
# The REAL Linux-host OHOS clang 15.0.4 (the twin of the Windows one DevEco ships).
# Download -> verify -> extract into its own new dir -> prove compile AND link,
# with NO shim, so we learn whether the toolchain is self-sufficient.
set -uo pipefail

BASE="$HOME/cybuild"
DL="$BASE/dl15f"        # download: its own new dir
TC="$BASE/clang15"      # extract: its own new dir
T="$BASE/t16"           # test tree
SRNAT="$BASE/sysroot"   # native-fs sysroot copy (already made)
SRWIN="/mnt/c/Program Files/Huawei/DevEco Studio/sdk/default/openharmony/native/sysroot"

F='clang_linux-x86_64-57fd63-0530_sp3.tar.bz2'
URL="https://repo.huaweicloud.com/harmonyos/compiler/clang/15.0.4-57fd63_sp3/linux/$F"

for d in "$DL" "$TC" "$T"; do
  [ -e "$d" ] && { echo "FATAL: $d exists"; exit 1; }
  mkdir -p "$d"
done

echo "=== download (488 MB) ==="
curl -fsSL --retry 3 -o "$DL/$F" "$URL" || exit 1
curl -fsSL --retry 3 -o "$DL/$F.sha256" "$URL.sha256" || exit 1
ls -l "$DL" | sed 's/^/  /'
echo "-- sha256 (the .sha256 holds the hash ONLY — compare by hand) --"
want=$(tr -d ' \t\r\n' < "$DL/$F.sha256")
got=$(sha256sum "$DL/$F" | cut -d' ' -f1)
echo "  want: $want"
echo "  got : $got"
[ "$want" = "$got" ] && echo "  MATCH" || { echo "  MISMATCH — STOP"; exit 1; }

echo
echo "=== extract ==="
tar -xjf "$DL/$F" -C "$TC" || exit 1
echo "  top:"; ls "$TC" | head -12 | sed 's/^/    /'
CL=$(find "$TC" -maxdepth 3 -name clang | head -1)
echo "  clang: ${CL:-NOT FOUND}"
[ -z "${CL:-}" ] && exit 1
"$CL" --version 2>&1 | head -3 | sed 's/^/    /'
TCROOT=$(dirname "$(dirname "$CL")")
echo "  -- the tools --"
for t in clang clang++ clang-cpp llvm-ar llvm-ranlib llvm-nm llvm-strip llvm-readelf ld.lld lld; do
  if [ -e "$TCROOT/bin/$t" ]; then printf '    %-14s present\n' "$t"
  elif [ -e "$(dirname "$CL")/$t" ]; then printf '    %-14s present (here)\n' "$t"
  else printf '    %-14s —\n' "$t"; fi
done

echo
echo "=== is it self-sufficient? runtime dir + CRT objects it ships ==="
"$CL" --target=aarch64-linux-ohos -print-runtime-dir 2>/dev/null | sed 's/^/  runtime-dir: /'
RD=$("$CL" --target=aarch64-linux-ohos -print-runtime-dir 2>/dev/null)
[ -n "$RD" ] && ls "$RD/lib/aarch64-linux-ohos" 2>/dev/null | head -12 | sed 's/^/    /'
echo "  crt objects it ships:"
find "$TCROOT" -name 'crt*o' 2>/dev/null | head -10 | sed 's/^/    /'
echo "  count: $(find "$TCROOT" -name 'crt*o' 2>/dev/null | wc -l)"

printf 'int t16(void){return 42;}\n' > "$T/s.c"
printf '#include <stdio.h>\n#include <string.h>\n#include <stdlib.h>\nint main(void){char*p=strdup("hi");puts(p);free(p);return 0;}\n' > "$T/m.c"
RE="$TCROOT/bin/llvm-readelf"
mach() { "$RE" -h "$1" 2>/dev/null | grep -i '^\s*Machine' | head -1 | tr -s ' '; }

run() {
  local label="$1" sr="$2"; shift 2
  echo
  echo "--- $label"
  "$CL" --target=aarch64-linux-ohos "--sysroot=$sr" "$@" -fPIC -O2 -c -o "$T/o.o" "$T/s.c" 2>&1 | head -4
  local ce=${PIPESTATUS[0]}
  "$CL" --target=aarch64-linux-ohos "--sysroot=$sr" "$@" -shared -o "$T/x.so" "$T/o.o" 2>&1 | head -4
  local se=${PIPESTATUS[0]}
  "$CL" --target=aarch64-linux-ohos "--sysroot=$sr" "$@" -O2 -o "$T/x.elf" "$T/m.c" 2>&1 | head -4
  local le=${PIPESTATUS[0]}
  printf '  compile=%-3s  link .so=%-3s  link exe=%-3s   %s\n' "$ce" "$se" "$le" \
    "$([ -f "$T/x.so" ] && echo ".so $(wc -c <"$T/x.so") B $(mach "$T/x.so")" || echo 'no .so')"
  rm -f "$T/x.so" "$T/x.elf" "$T/o.o"
}

run "E: clang-15, NATIVE sysroot, NO shim, no -fuse-ld" "$SRNAT"
run "F: clang-15, NATIVE sysroot, -fuse-ld=lld"         "$SRNAT" -fuse-ld=lld
run "G: clang-15, /mnt/c sysroot,  -fuse-ld=lld"        "$SRWIN" -fuse-ld=lld

echo
echo "=== verdict: does clang-15 need the shim at all? ==="
echo "  (if E/F/G all show 0/0/0, it is self-sufficient — use it, drop the shim)"
