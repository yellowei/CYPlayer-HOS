/*
 * The subtitle decode + parse layer — task 2.9: decoder subtitle-frame output plus ASS/SSA
 * event parsing with style-command stripping (specs/player-core-ffmpeg, 字幕轨).  The display
 * side is 3.6; this file stops at "the parsed events, honestly reported".
 *
 * WHAT THE SPEC ASKS FOR, and what this file therefore does:
 *   - decode a subtitle stream's packets into events (start, end, text);
 *   - ASS/SSA event parsing INCLUDING style-command stripping — the source project implemented
 *     decode+parse and lacked a display end; this is the parse, and the stripping is the part
 *     the spec names, so it is the part the golden checks.
 *   - seek alignment: after a seek, the events match the new position and nothing stale rides
 *     along (specs scenario 二; the test is the verification).
 *
 * THE STRIPPING IS OURS, stated because it is a decision: FFmpeg's ass decoder hands over the
 * raw dialogue line (rect type SUBTITLE_ASS, the line in the rect's `ass` field — `text` is
 * what the other decoders fill, and the {\...} override codes are still in it —
 * the reference tool's srt re-encode renders those codes as <b> markup from the parsed style
 * flags, which is how this was MEASURED, not recalled).  The stripping lives in the consumer of
 * the rect — for FFmpeg that consumer is a filter or a muxer; for us it is ass_event_text() +
 * strip_ass_text() below: take the Text field of a full event line (the packet carries the whole
 * comma-separated line — measured), drop {\...} override groups, map \N (and \n) to newlines,
 * pass everything else through.
 * ~30 lines, fully ours, validated against the reference's measured answer on the golden.
 *
 * THE GOLDEN, because the baseline records measurements and not assumptions
 * (tests/golden/expected_subs.json, generator third_party/build/golden-sub.sh):
 *   - every timestamp carries a +23 ms offset from the authored ASS times, consistently across
 *     both tracks — the container/decoder path's own timing (the packet pts: the decoder's
 *     display window is relative to it, and absolute = pts + window), recorded not smoothed;
 *   - the multi-line cue comes out as one event with a real newline (the reference's srt output
 *     shows one block, two lines — so multiple rects within one AVSubtitle are joined with \n,
 *     and that is what the baseline records);
 *   - an input-level seek decodes from the seek point ONWARD: the event that COVERS the target
 *     is not re-decoded, because its packet sits before the seek (measured on the reference:
 *     after -ss 3, CUE-TWO at 2523-4023 is gone and the list starts at CUE-THREE).  So the seek
 *     here uses av_seek_frame WITHOUT AVSEEK_FLAG_BACKWARD — matching the measured behavior;
 *     BACKWARD would pull the covering event back in, and the reference does not do that.
 *
 * TIMES ARE ABSOLUTE MEDIA TIME, always, in microseconds — the house unit (demux.h, decode.h).
 * The reference CLI reports seek-relative times (1523 = 4523 − 3000); a player needs absolute
 * positions, so the baseline records absolute and the test compares absolute.
 *
 * Fixed-size buffers, the same rule demux.h states for the probe: the path under test should not
 * carry our bookkeeping.  32 events is well above the fixture's 4 per track; 256 chars well above
 * its longest cue.  A real ASS file with hundreds of events will need growth — that is 3.6's
 * problem to meet, and saying so here is cheaper than meeting it inside a display callback.
 */
#ifndef CYPLAYER_SUBTITLES_H
#define CYPLAYER_SUBTITLES_H

#include <stddef.h>
#include <libavcodec/avcodec.h>   /* AVPacket / AVSubtitle — task 3.6's live-path entry */
#include <libavutil/rational.h>   /* AVRational */

#define SUB_MAX_EVENTS 32
#define SUB_TEXT_MAX   256
#define SUB_LANG_MAX   16

struct sub_event {
  long long start_us;             /* absolute media time, µs — the +23 ms golden offset included */
  long long end_us;
  char text[SUB_TEXT_MAX];        /* override codes stripped, \N as \n, rects joined with \n */
};

struct sub_track {
  int stream_index;
  char language[SUB_LANG_MAX];    /* the stream's language tag, empty when absent (demux.h's rule) */
  unsigned int nb_events;
  struct sub_event events[SUB_MAX_EVENTS];
};

/* Opens `url` (through demux_open, so smbp:// routes through the D3 bridge like everywhere
 * else), verifies the stream is a subtitle stream, decodes its packets, and fills `out`.
 * start_us == 0 decodes from the top; start_us > 0 seeks there first — the seek-alignment
 * path, measured behavior stated in the header.  Returns 0, or -1 with a reason in `err`. */
int subtitles_parse(const char *url, int stream_index, long long start_us,
                    struct sub_track *out, char *err, size_t errlen);

/* Task 3.6's live path: one decoded subtitle packet -> one event, through the SAME strip and
 * the SAME absolute-time rule the golden validated (the +23 ms rides along honestly — the
 * header's measurements are the parse's AND this path's).  The playback loop calls it on its
 * own thread (the demuxer's owner — playback.h) and forwards the event to ArkTS through the
 * event bridge.  Returns 1 when an event was filled, 0 when the packet carries no displayable
 * text (nothing to show, nothing to say).  The bridge's msg field is 256 — display text that
 * long is rare and truncates there, not here. */
int subtitles_event_from_packet(const AVPacket *pkt, const AVSubtitle *sub,
                                AVRational time_base,
                                long long *start_us, long long *end_us,
                                char *out, size_t outlen);

#endif /* CYPLAYER_SUBTITLES_H */
