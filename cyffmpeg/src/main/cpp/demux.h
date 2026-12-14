/*
 * The demux layer — task 2.1: open a source with avformat, probe it, enumerate the streams.
 * This is the bottom of the native kernel (D1); 2.2 puts a decode thread on top of it, so
 * the shape here is chosen for that and not for the smoke test that first exercises it.
 *
 * URLs route by prefix: smbp:// goes through the D3 bridge (avio_alloc_context over
 * libsmb2), everything else goes straight to avformat.  That routing is the entire reason
 * the bridge exists — FFmpeg has no SMB client that does not drag in libsmbclient, and
 * libsmbclient would force --enable-gpl and rewrite D12's licence posture on the spot.
 *
 * Field names here are read off the installed headers, not recalled: FFmpeg 7.x renamed
 * the codecpar channel layout field to ch_layout, and profile lives on codecpar, not on
 * the codec.  Getting these from memory is how you end up with a struct that silently
 * reports zeros.
 */
#ifndef CYPLAYER_DEMUX_H
#define CYPLAYER_DEMUX_H

#include <stddef.h>
#include <stdint.h>   /* int64_t — the open deadline in struct demux_source */

/* Headroom, not a limit we expect to hit — the golden files carry five streams each.
 * Fixed-size because the smoke test wants no allocation on the path being tested. */
#define DEMUX_MAX_STREAMS 16
#define DEMUX_NAME        64

/* Seconds, as a decimal count of microseconds.  -1 means the container genuinely does not
 * report it — which is a real answer and not a failure: matroska leaves per-stream duration
 * unset where mp4 fills it in, and that difference is part of the golden baseline rather
 * than a surprise to be smoothed over. */
#define DEMUX_NO_DURATION (-1LL)

struct demux_stream {
  int index;                       /* the avformat stream index, not a display order */
  char codec_type[16];             /* video | audio | subtitle */
  char codec_name[DEMUX_NAME];
  char profile[DEMUX_NAME];        /* empty when the codec has no profile for this stream */
  int width, height;               /* video only, 0 otherwise */
  char pix_fmt[32];                /* video only */
  int sample_rate, channels;       /* audio only, 0 otherwise */
  char channel_layout[32];         /* audio only */
  long long duration_us;           /* DEMUX_NO_DURATION when not reported */
  long long nb_frames;             /* 0 when not known, which is FFmpeg's own answer too */
  char language[16];               /* the stream's language tag, empty when absent */
};

struct demux_info {
  char container[DEMUX_NAME];      /* avformat's own format name list, e.g. "mov,mp4,m4a,…" */
  long long duration_us;
  unsigned int nb_streams;
  struct demux_stream streams[DEMUX_MAX_STREAMS];
};

/* An OPENED source — the avformat context plus, on the bridge path, the AVIOContext that
 * backs it.  They are owned together because the ownership rules in demux.c's header comment
 * only make sense together: the bridge is ours (AVFMT_FLAG_CUSTOM_IO says so) and the context
 * may or may not be, depending on which call failed.
 *
 * This exists so the smbp routing rule lives in exactly one place.  2.2's decode layer opens
 * sources through here rather than re-implementing it, and demux_probe does too.  The struct
 * tags are used instead of FFmpeg's typedefs so this header stays free of libavformat —
 * re-typedef'ing the same tag is legal C11 but it is a thing to get wrong, and the tag form
 * is the same type either way. */
struct demux_source {
  struct AVFormatContext *fmt;
  struct AVIOContext *bridge;   /* NULL unless the url was smbp:// */
  /* Task 6.3: the network-open deadline (av_gettime_relative, 0 = none) and its hit flag.
   * They live in the struct because libavformat's interrupt_callback holds this address;
   * the deadline is cleared once the open finishes — a session's reads are not a timeout. */
  int64_t open_deadline_us;
  int open_timed_out;
  /* Task 6.3b: the caller's cancel flag (NULL = not cancellable).  stop() on an instance whose
   * open is still in flight sets it; the same interrupt callback reads it, so the abandoning
   * side never has to touch avformat.  `open_cancelled` is the answer, so the caller can tell
   * "the user gave up" from "the host did not answer". */
  volatile int *cancel_flag;
  int open_cancelled;
};

/* Task 5.3: the things a caller must be able to supply WITHOUT putting them in the URL.
 * The URL spelling keeps working (old callers pass NULL here); what changes is that a
 * password no longer has to travel as part of the string that gets logged, shown in a
 * title, or echoed in an error. */
struct demux_media_options {
  const char *user;      /* NULL or "" = keep whatever the URL's userinfo says */
  const char *password;  /* NULL or "" = no password (anonymous, or the URL's) */
  /* sftp: 1 asks libssh to check the host key against known_hosts before any credential is
   * used, which is the only way a host-key failure can be told apart from a wrong password.
   * 0 leaves ffmpeg's default (no verification) — the behaviour every existing caller has. */
  int verify_host;
  /* sftp + verify_host: the known_hosts file to check against.  NULL or empty means libssh's
   * default — $HOME/.ssh/known_hosts, and HOME is "/" inside this process. */
  const char *known_hosts;
};

/* Opens `url` — through the D3 bridge if it is smbp://, straight to avformat otherwise — and
 * runs avformat_find_stream_info.  On success the caller owns `src` and must close it; on
 * failure nothing is left behind.  Returns 0, or -1 with a reason in `err`. */
int  demux_open(const char *url, struct demux_source *src, char *err, size_t errlen);

/* Task 6.3b: the same open, abandonable.  `cancel_flag` is the caller's own flag (a volatile
 * int it owns); the open's deadline callback also reads it, so an open in flight can be given
 * up without waiting out its deadline.  Returns -1 with "open cancelled" in `err` when the
 * flag was seen — the caller then knows the failure was its own doing. */
int  demux_open_cancellable(const char *url, struct demux_source *src,
                            volatile int *cancel_flag, char *err, size_t errlen);

/* Task 5.3: the same open with credentials/switch injection.  `mo` may be NULL (identical to
 * demux_open_cancellable).  The URL is left untouched: the userinfo is spliced into a local
 * copy, which never leaves this file — that is what keeps the password out of every log. */
int  demux_open_cancellable_opts(const char *url, const struct demux_media_options *mo,
                                 struct demux_source *src, volatile int *cancel_flag,
                                 char *err, size_t errlen);

/* Task 5.3: `scheme://user:secret@host/path` -> `scheme://user:***@host/path`.  Anything that
 * logs, displays or returns a URL it did not compose itself goes through here first; `out`
 * may be `in` (the rewrite is never longer than the original). */
void demux_redact_url(const char *in, char *out, size_t outlen);

void demux_close(struct demux_source *src);

/* Opens `url`, runs avformat_find_stream_info, and fills `out`.  Returns 0 on success, or
 * -1 with a reason in `err` — the reason is the point, because "it did not open" without
 * one cannot be told apart from a wrong path.  Everything it allocates is freed before it
 * returns; nothing here outlives the call. */
int demux_probe(const char *url, struct demux_info *out, char *err, size_t errlen);

#endif /* CYPLAYER_DEMUX_H */
