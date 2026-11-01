# 集成文档 — CYPlayer-HOS

The document the specs' 集成文档 references: declared limits, measured numbers,
device-pending behaviour.  Started by task 4.4 (the concurrency ceiling); task 5.2
appends the kernel-A/B capability boundary.  Facts here are measured on the box named,
with the date; anything not measured here is marked pending and says who owes it.

## 并发实例上限 (spec list-playback) — measured 2026-10-31

**Declared cap: 8** — the registry size (`playback.h`, `PLAYBACK_MAX_INSTANCES`).  The
9th `createInstance()` answers 0: a clean, predictable refusal (the spec's 可预期 bar),
and destroy hands slots back.  Tested (`Concurrency.test.ets`).

**Measured on the emulator** (x86_64, GPU passthrough): a ladder of 1→3 test instances
on top of the test page's resident players (~3 — the 4.1 test page's list stage is a
live integrator), so the live totals are ~4/5/6 players, 5 s sampling windows, fixture
listfixture.mkv (45 s, mpeg4+aac):

| live players | pace (advance / wall) | frames drawn / 5 s | frames dropped / 5 s |
|---|---|---|---|
| ~4 | 100% (5.06 s / 5.00 s) | 123 | 2 |
| ~5 | 100% (4.96 s / 5.00 s) | 123 / 121 | 2 / 3 |
| ~6 | 100% (5.00 / 5.00 / 4.90 s) | 122 / 122 / 123 | 3 / 3 / 1 |

Every instance's clock advanced and its drawn counter advanced; no crash.  Drops are
single-digit — the 100 ms sync budget engages occasionally, and it is COUNTED: the loop
keeps per-instance `frames_drawn`/`frames_dropped` and `statusH` reports them (the
counters are the non-silence — the spec forbids silent drops, not drops).

Clarifying 4.1's "~1-2 capacity" note: that was the 100-cycle RECYCLE test (the VM's
LMK watermark is never met; the harness needs memory headroom), not the steady-state
playback ceiling.  Steady state on this emulator holds at least 6 at full pace.

**On a real device** the declared 8 assumes hardware decode (the emulator's codecs fall
back — both create paths fail or lose app-addressable buffers there).  The device
measures the supportable number; the clauses below are its.

## 降级行为 (spec: 可预期降级, 无静默丢帧, 无崩溃)

- **Per-instance sync counters** (native, added with 4.4): the loop's two outcomes —
  drawn and dropped — are counted and reported through `statusH`.  A drop under load
  is the allowed degradation; a drop nobody can see is what the spec forbids.
- **Buffer-window shrink**: the decode loop shrinks at the configured window (2.x);
  the window settings are applied at prepare (the settings-api semantics: pre-prepare
  only).
- **Decode-concurrency fallback**: on a real device the hardware decoder's instance
  limit is the binding constraint; the emulator has no hardware path (both codecs fall
  back), so the fallback's numbers are device-pending.
- **Past the declared cap**: `createInstance` answers 0 — a clean refusal (tested).
- **Framework FD retention** (measured, 4.1): the OH audio framework keeps ~6 fds
  (shm/eventfd) per renderer past Release on this emulator — integrators watching fd
  counts across many recycles should expect it; it is framework-side, not the library.

## Device-pending clauses (recorded here per their owning tasks)

- **100-cycle recycle (4.1):** ran as 10 cycles on this VM (the LMK watermark is never
  met; the harness needs the memory headroom).  The 10/20-cycle discriminator passed:
  threads/contexts plateau (framework fixed offset +4/+2), FDs accumulate ~6/cycle (the
  framework retention above).  The 100-cycle number is a real device's.
- **RSS (4.1):** recorded, asserted on a real device — the VM's MB-scale reclaim swamps
  the per-cycle delta.
- **Race clock semantics (4.2):** the two races assert STRUCTURE on the emulator (the
  re-arm edges complete; the survived field is unpolluted — the spec's 不应用 means the
  pending seek dies with the mechanism).  The clock-dependent halves are device-pending
  (the rebuilt audio path's clock is this VM's floor).
- **Speed pace effect (3.3/4.2):** Sonic is bypassed on the emulator (heap corruption
  as linked — audio.c's site comment is the record).  The speed feature's live test
  re-enables it (flip `SONIC_BYPASS` to 0) and re-measures on a real device first.

## 内核能力边界 (design D13) — kernel A / kernel B

The two kernels share the CONTROL SHAPE (`PlayerKernel` — 同名同形) and the
surface-lifecycle contract (D10's bind/unbind).  They do NOT share the render pipeline
(kernel B: EGL/GLES; kernel A: the system media framework renders straight to the same
surface) and they are NOT interchangeable — the spec refuses the promise and D13 keeps the
split honest: kernel B (the FFmpeg core) is the main kernel, kernel A (the system player)
the restricted subset.

**Protocol boundary — the dividing line.** Kernel A reaches what the system media framework
reaches: local files, HTTP(S), HLS.  RTMP, RTSP and smbp (the libsmb2 bridge) are kernel B
only: kernel A's prepare answers them with a distinguishable "protocol not supported" error
(tested — KernelA.test), the instance takes the machine's error edge, and reset returns it
to idle, fully usable.  Business that needs these protocols uses kernel B.

**Kernel A's subset, stated (the panel gate reads the same answers via
`capabilities()`):** speed snaps to the system's steps (0.5/1.0/1.25/1.5/1.75/2.0 within
the settings range — PlaybackSpeed is an enum, not a continuum); volume/seek apply;
renderMode, the buffer window, the hardware-decode switch and deinterlace have no system
knob (stored, not applied); the clarity selection has no tiers and the subtitle feed is
kernel B's — the panel HIDES those entries on kernel A (the spec's 隐藏或禁用; hiding is
the half implemented).

**Kernel A's speed non-transposition is system-given** (D13's account, the line this doc
owes): the range, the algorithm and the latency follow the system version.  If some
HarmonyOS version regresses it, kernel A's behavior changes with it; kernel B is
unaffected.

**Mechanics an integrator should know** (the adapter does these; stated so nobody is
surprised): app-local file paths go through an fd the app opens — the media service is
another process and cannot open the sandbox mount view; the source setters land async, so
the surface/prepare steps wait for the 'initialized' callback.

**Kernel B's network opens are bounded** (task 5.3, measured 2026-11-01): http(s)/rtmp/rtsp
opens carry a 5 s socket timeout.  The reason is measured, not decorative — the demo's
one-click regression got appfreeze'd on this VM: a hung RTSP connect blocked the main thread
~9 s and the system's main-thread freeze threshold (~6 s) killed the process mid-run.  Local
paths and the smbp bridge (its own 10 s) are untouched.  The honest limit: the demo's legs
open on the UI thread, so a network open that SUCCEEDS slower than the freeze threshold
would still trip it — on a real network opens are fast and the timeout covers the hang.
