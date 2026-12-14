/*
 * The AVIO bridge over libsmb2 — design D3's main path.
 *
 * FFmpeg has no SMB client that does not drag in libsmbclient, and configure hangs
 * `libsmbclient_protocol_deps="libsmbclient gplv3"` off it — so taking that route would
 * force --enable-gpl and rewrite D12's licence posture on the spot.  The protocol piece
 * is therefore ours: avio_alloc_context with read/seek callbacks, sitting on libsmb2's
 * SYNC API.  That is exactly the mechanism FFmpeg's own protocol plugins use underneath,
 * not a side door.
 *
 * The spec (protocol-support) promises the CAPABILITY — "SMB2/3 片源,前缀 smbp://" — and
 * never says the protocol is FFmpeg-native, so this needs no spec change.
 *
 * Include order is load-bearing: libsmb2's public header is not self-contained (it uses
 * size_t / time_t / uint8_t / SMB2_GUID_SIZE without including stddef, time, stdint or
 * smb2/smb2.h, where the last two live).  Its own sources include those first; so must we.
 */
#ifndef CYPLAYER_AVIO_SMBP_H
#define CYPLAYER_AVIO_SMBP_H

#include <stddef.h>
#include <stdint.h>
#include <time.h>            /* time_t — smb2/smb2.h line 37 uses it and does not include it */

#include <libavformat/avio.h>

/* Everything the bridge needs to reach one file.  `server` is host[:port]; `share` is the
 * share name; `path` is the path inside the share with NO leading '/'.  That last part is
 * measured, not stylistic — smb2_open fails when the path carries one (2026-10-21), which
 * is why demux.c's URL parser strips it rather than passing the URL through. */
struct smb_target {
  const char *server;
  const char *share;
  const char *path;
  const char *user;      /* NULL -> libsmb2's own default */
  const char *password;
  const char *domain;
  int timeout_s;         /* 0 -> libsmb2's default */
};

/* Opens `t` and returns a read-ready AVIOContext, or NULL with a reason in `err`.
 * On success the returned context owns a bridge handle; give it back to
 * avio_smbp_close() and nothing leaks. */
AVIOContext *avio_smbp_open(const struct smb_target *t, char *err, size_t errlen);

/* Reverse of the above.  Safe on NULL.  Tolerates an already-EOF'd connection —
 * libsmb2's teardown on a dead socket returns an error, and that must not look like a
 * leak to the caller. */
void avio_smbp_close(AVIOContext *avio);

#endif /* CYPLAYER_AVIO_SMBP_H */
