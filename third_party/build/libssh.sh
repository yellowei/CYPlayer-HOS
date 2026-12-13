#!/usr/bin/env bash
# libssh 0.11.5, client-only, static, crypto backend mbedTLS (task 5.1).
# FFmpeg's libssh.c (sftp://) is the only consumer; server mode, pcap and GSSAPI are
# all dead weight for a player and are switched off so they cannot drag in deps.
set -euo pipefail
. "$(dirname "$0")/paths.sh"

VER="0.11.5"
D="${LIBSSH_SRC:-$SRC/libssh-$VER}"
B="$BLD/libssh-$VER-$ABI"
JOBS=4

[ -f "$D/CMakeLists.txt" ] || { echo "FATAL: no CMakeLists.txt in $D (run get-libssh.sh first)"; exit 1; }

echo
echo "=== sandbox patch: an app uid has no NSS entry ==="
# ssh_options_apply() — called from ssh_connect, i.e. before ffmpeg sets the URL's user —
# asks ssh_get_local_username() for a default.  That is getpwuid_r(getuid()), and an
# OpenHarmony app uid has no /etc/passwd entry, so it returns NULL and libssh answers
# "Couldn't apply options" (a bare -5 upstream) before one packet leaves the process.
# Fall back to USER/LOGNAME, then a placeholder; ffmpeg overwrites the name from the URL
# before authenticating, so it never reaches a server.  The home-directory expansion gets
# the same treatment (HOME may be unset in an app process).  Idempotent.
PATCHED=0
if ! grep -q CY_PLAYER_NO_NSS "$D/src/misc.c"; then
  python3 - "$D/src/misc.c" <<'PY'
import io, sys
p = sys.argv[1]
s = io.open(p, encoding='utf-8').read()
old_user = """    rc = getpwuid_r(getuid(), &pwd, buf, NSS_BUFLEN_PASSWD, &pwdbuf);
    if (rc != 0 || pwdbuf == NULL) {
        return NULL;
    }
"""
new_user = """    rc = getpwuid_r(getuid(), &pwd, buf, NSS_BUFLEN_PASSWD, &pwdbuf);
    if (rc != 0 || pwdbuf == NULL) {
        /* CY_PLAYER_NO_NSS: an OpenHarmony app uid has no passwd entry. */
        const char *env = getenv("USER");
        if (env == NULL || env[0] == '\\0')
            env = getenv("LOGNAME");
        if (env == NULL || env[0] == '\\0')
            env = "player";
        return strdup(env);
    }
"""
old_home = """    rc = getpwuid_r(getuid(), &pwd, buf, NSS_BUFLEN_PASSWD, &pwdbuf);
    if (rc != 0 || pwdbuf == NULL ) {
        szPath = getenv("HOME");
        if (szPath == NULL) {
            return NULL;
        }
"""
new_home = """    rc = getpwuid_r(getuid(), &pwd, buf, NSS_BUFLEN_PASSWD, &pwdbuf);
    if (rc != 0 || pwdbuf == NULL ) {
        szPath = getenv("HOME");
        if (szPath == NULL) {
            return strdup("/");   /* CY_PLAYER_NO_NSS: only used to expand "~/.ssh" */
        }
"""
assert old_user in s, "ssh_get_local_username block moved — revisit the patch"
assert old_home in s, "ssh_get_user_home_dir block moved — revisit the patch"
s = s.replace(old_user, new_user, 1).replace(old_home, new_home, 1)
io.open(p, 'w', encoding='utf-8').write(s)
print("  patched src/misc.c (username + home dir)")
PY
  PATCHED=1
fi
if [ "$PATCHED" = 0 ]; then echo "  already patched — skipped"; fi
grep -n "CY_PLAYER_NO_NSS" "$D/src/misc.c" | sed 's/^/  /'

# Second patch: init.c.  libssh carries a constructor that runs _ssh_init() at .so load and
# CACHES its result; once that load-time attempt fails, every later ssh_init() answers the
# cached failure without retrying, and ssh_get_random then runs on a zeroed DRBG (the NULL
# call the handshake crashed on, measured 2026-12-13).  Make a failure non-sticky and make
# the step visible in the return code: -11 threads, -12 crypto, -13 dh, -14 socket.
if ! grep -q CY_PLAYER_INIT_RETRY "$D/src/init.c"; then
  python3 - "$D/src/init.c" <<'PY'
import io, sys
p = sys.argv[1]
s = io.open(p, encoding='utf-8').read()
old = """    _ssh_initialized++;

    if (_ssh_initialized > 1) {
        rc = _ssh_init_ret;
        goto _ret;
    }

    rc = ssh_threads_init();
    if (rc) {
        goto _ret;
    }

    rc = ssh_crypto_init();
    if (rc) {
        goto _ret;
    }

    rc = ssh_dh_init();
    if (rc) {
        goto _ret;
    }
"""
new = """    /* CY_PLAYER_INIT_RETRY: a load-time failure must not be permanent. */
    if (_ssh_init_ret < 0)
        _ssh_initialized = 0;

    _ssh_initialized++;

    if (_ssh_initialized > 1) {
        rc = _ssh_init_ret;
        goto _ret;
    }

    rc = ssh_threads_init();
    if (rc) {
        rc = -11;
        goto _ret;
    }

    rc = ssh_crypto_init();
    if (rc) {
        rc = -12;
        goto _ret;
    }

    rc = ssh_dh_init();
    if (rc) {
        rc = -13;
        goto _ret;
    }
"""
assert old in s, "init.c block moved — revisit the patch"
io.open(p, 'w', encoding='utf-8').write(s.replace(old, new, 1))
print("  patched src/init.c (retry + step codes)")
PY
fi
grep -n "CY_PLAYER_INIT_RETRY" "$D/src/init.c" | sed 's/^/  /'

echo
echo "=== source ==="
echo "  $D"
grep -m1 -E '^project\(libssh VERSION' "$D/CMakeLists.txt" 2>/dev/null | sed 's/^/  /' || true

echo
echo "=== configure (WITH_MBEDTLS — the option name in 0.11.x — client only) ==="
rm -rf "$B/cmake-out"; mkdir -p "$B/cmake-out"
cmake -S "$D" -B "$B/cmake-out" \
  -DCMAKE_TOOLCHAIN_FILE="$BUILD/ohos-toolchain.cmake" \
  -DCMAKE_INSTALL_PREFIX="$OUT" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_PREFIX_PATH="$OUT" \
  -DBUILD_SHARED_LIBS=OFF \
  -DWITH_MBEDTLS=ON \
  -DWITH_GCRYPT=OFF \
  -DWITH_SERVER=OFF \
  -DWITH_SFTP=ON \
  -DWITH_ZLIB=OFF \
  -DWITH_GSSAPI=OFF \
  -DWITH_EXAMPLES=OFF \
  -DWITH_PCAP=OFF \
  -DWITH_NACL=OFF \
  -DWITH_SYMBOL_VERSIONING=OFF \
  -DWITH_DEBUG_CALLTRACE=OFF \
  -DUNIT_TESTING=OFF \
  -DWITH_INTERNAL_DOC=OFF \
  2>&1 | tail -30

echo
echo "=== build (-j$JOBS) ==="
cmake --build "$B/cmake-out" -j"$JOBS" 2>&1 | tail -15

echo
echo "=== install ==="
cmake --install "$B/cmake-out" 2>&1 | tail -15

echo
echo "=== what landed ==="
ls -l "$OUT/lib"/libssh*.a 2>/dev/null | sed 's/^/  /'
echo "  pkgconfig:"; ls "$OUT/lib/pkgconfig" 2>/dev/null | sed 's/^/    /'
echo "  headers:";   ls "$OUT/include/libssh" 2>/dev/null | head -8 | sed 's/^/    /'

echo
echo "=== verify: really aarch64, and the entry points FFmpeg calls ==="
"$READELF" -h "$(find "$B/cmake-out" -name '*.o' -print -quit)" 2>/dev/null | grep -iE 'Class|Machine' | tr -s ' ' | sed 's/^/  /'
for s in ssh_init ssh_new ssh_options_set ssh_connect ssh_userauth_password ssh_userauth_publickey_auto \
         sftp_new sftp_init sftp_open sftp_read sftp_seek64 sftp_close sftp_free; do
  hit=$("$NM" "$OUT/lib/libssh.a" 2>/dev/null | grep -E " T $s\$" || true)
  if [ -n "$hit" ]; then mark=present; else mark=MISSING; fi
  printf '  %-28s %s\n' "$s" "$mark"
done

echo
echo "=== the .pc FFmpeg will read — and the one edit it needs ==="
# Upstream's libssh.pc records neither the crypto backend nor the static deps, so a
# pkg-config-driven static link answers `undefined reference to mbedtls_*` (the archive
# that needs them is named last).  Libs.private is the correct metadata: it is only read
# with --static, which is exactly how this project links.  Idempotent: skipped if present.
PC="$OUT/lib/pkgconfig/libssh.pc"
if [ -f "$PC" ] && ! grep -q '^Libs.private:' "$PC"; then
  printf 'Libs.private: -lmbedcrypto -lmbedx509 -lmbedtls -lpthread\n' >> "$PC"
  echo "  appended Libs.private (mbedTLS backend, statically linked)"
fi
sed 's/^/  /' "$PC" 2>/dev/null || echo "  no libssh.pc — FFmpeg would fail here"

echo
echo "=== the crypto backend actually linked in (must be mbedcrypto, not openssl) ==="
printf '  mbedtls imports: %s\n' "$("$NM" "$OUT/lib/libssh.a" 2>/dev/null | grep -cE ' U (mbedtls_|mbed_|psa_)' || true)"
printf '  openssl imports: %s\n' "$("$NM" "$OUT/lib/libssh.a" 2>/dev/null | grep -cE ' U (OPENSSL_|EVP_|BN_)' || true)"

echo
echo "=== and what our pkgconf answers (FFmpeg asks exactly this way) ==="
"$PKGCONFIG" --modversion libssh 2>&1 | sed 's/^/  modversion: /' || true
"$PKGCONFIG" --cflags --libs --static libssh 2>&1 | sed 's/^/  cflags+libs: /' || true
