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

## 基线验收 (task 5.5) — the demo full-feature checklist — 2026-11-02

Run on the API 26 (HarmonyOS 26.0.0) device we have — the x86_64 emulator, instance
`cyplayer`, GPU passthrough.  Evidence basis: the automated mirror of the checklist — the
ohosTest suite — **85/85 green 2026-11-02** (82 + the 3 screenshot tests); the demo's own
one-click protocol regression 7/7 (5.3); the clean-environment ohpm install → build → run
(5.4, native answers 7.1.5); the demo's panel 截图 entry answers on the fallback path
(shot.png lands in filesDir).  No feature that can run on this device shows degradation.

| 功能面 | status here | evidence |
|---|---|---|
| 探测/依赖/ffmpeg 命令 | green | FfMain; the 5.4 clean-env run |
| 解封装/解码 golden | green | GoldenDemux / GoldenDecode |
| 硬件解码 ladder | falls back here | the codec inventory (AVC ladder passes, buffers not app-addressable; HEVC fails at create) — the hardware data paths are device-pending |
| 渲染主路径 (GL, 三模式) | green | the renderprobe green pixel; the demo's per-mode screenshots (2.4); the garbled-testsrc passthrough caveat stands |
| RGB 回退路径 | green | byte-for-byte vs the reference tool (Screenshot.test) |
| 截图 (render-pipeline 截图) | CLOSED 2026-11-02 | the verb is async (the loop answers through the request pattern — a paused loop parks and never answers on its own); the answer fires on the draw, right before the swap; the fallback path byte-for-byte; the GL path byte-exact where a context is free — on this emulator the list stage holds the ~1-2-context ceiling, so the GL leg records the refusal; the direct two-path same-fixture check is device-pending (no fixture takes both paths here) |
| 音频 / 音画同步 | green | AudioTrack; the clocks; the 5.3 audio-anchor fix |
| 变速 (Sonic) | inert here | the bypass clause above — device-pending |
| 字幕 | green | SubtitleGolden / Subtitles |
| 清晰度切换 | green | ClaritySwitch |
| 手势 / 控制面板 / 断点 / 加载 | green | GestureInjection; the panel tests (the 截图 entry wired this session); Breakpoint 6/6; the loading hysteresis |
| 多实例 / 列表 / 存活边界 | green | MultiInstance / ListScene / Concurrency; the 100-cycle + RSS clauses |
| 协议面 (HTTP/RTMP/RTSP/本地/smbp/HLS) | green | ProtocolRegression 7 legs; the demo one-click (5.3) |
| 内核边界 / 面板门 | green | KernelA 4/4 |
| 打包 (ohpm) | green | the 5.4 clean-env |

Device-pending clauses: the four above (100-cycle, RSS, race clock, speed pace) plus the
hardware data paths and the direct two-path same-fixture screenshot check.  A physical
API 26 device owes the re-run of everything this table marks pending, and the Sonic
re-measure with `SONIC_BYPASS` flipped to 0.
