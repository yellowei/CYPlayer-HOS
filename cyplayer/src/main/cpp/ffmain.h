/*
 * Task 2.8 — the ffmpeg command-line entry, callable (design D7, specs/protocol-support).
 *
 * The source project exposes ffmpeg_main(argc, argv) and hands its global lock to the
 * caller — its README makes you wrap the call in dispatch_semaphore_wait yourself.  A
 * cross-module locking convention is one forgotten include away from being broken, so the
 * lock lives HERE, inside the library: ffmain_run takes it, calls fftools' main() (the
 * source project's ffmpeg_main under its original name — the spec asks for equivalence,
 * not for the symbol), and hands back the CLI's exit code.  Callers get a lock-free entry — that is the spec's contract
 * (调用方 SHALL 无需手动加锁).
 *
 * What the mutex actually protects: fftools' per-run state — the option dicts
 * (cmdutils.c), the input/output/decoder/filtergraph arrays and the counters that index
 * them (ffmpeg.c), and the signal flags.  Two ffmpeg_main calls in flight at once would
 * trample each other's option-parsing state.  What makes SEQUENTIAL reruns safe is a
 * different patch — the statics reset scripted into third_party/build/ffmpeg.sh, because
 * 7.x fftools was rewritten for one-shot execution: it frees its arrays at the end of a
 * run without resetting the counters, so a second call would grow a fresh array from a
 * stale count and walk garbage slots.  Repeated calls under one lock are the contract
 * (the source project's README; the spec's 并发安全 requirement), so both halves are
 * load-bearing: the reset for sequential reruns, this mutex for concurrent ones.
 *
 * Sharp edge inherited from fftools, stated so nobody is surprised: a command that fails
 * hard can take the process down with it — the signal handler's >3-signals path calls
 * exit(123).  The 7.1.5 main() itself returns its code cleanly (goto finish), so valid
 * commands are well-behaved; the stress test passes valid commands.
 */
#ifndef FFMAIN_H
#define FFMAIN_H

#include <stddef.h>

/* Runs argv through ffmpeg_main under the internal mutex.  argc INCLUDES argv[0] — the
 * program name, the source project's convention ({"ffmpeg", "-ss", ...}).  Returns
 * ffmpeg_main's exit code (0 = success); -1 with err filled for our own failures (bad
 * argc).  Blocks for the duration — call it from a worker thread, not the JS thread. */
int ffmain_run(int argc, char **argv, char *err, size_t errlen);

#endif /* FFMAIN_H */
