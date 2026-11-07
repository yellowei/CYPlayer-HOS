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

## Device-run results (task 6.3) — DEL-AL20, API 26, arm64 — 2026-11-07/08

The physical device is here and the six device-pending accounts are settled, one by one,
with the screen held awake (the harness fact the emulator never taught us: a full-suite run
spans the phone's screen timeout, and a locked screen backgrounds the test ability — which
the system then kills cleanly, no fault log.  Hold the screen awake for full-suite runs;
`power-shell wakeup` every ~25 s works).

- **100-cycle recycle (4.1):** ran as 100 cycles on the device.  Threads back to baseline
  (≤6), render contexts back to baseline (≤2), FDs within the 6/cycle+12 tolerance — the
  framework's ~6-fd retention holds on real hardware too, which is what the spec's 回到基线
  clause now accounts for (tolerance wording added).  RSS: see below.
- **RSS (4.1):** asserted on the device, and it FAILS honestly — 100 cycles grew RSS by
  9,492–24,988 KB (three runs; the one-lifecycle ceiling itself measured −3,908 to +544 KB
  on the device, i.e. noisy), against the clause's bar of one lifecycle's steady-state
  occupancy.  ~100–250 KB/cycle of linear growth.  Recorded as the device's answer, not
  adjudicated away: the clause is strict and the device does not meet it.  Whether the
  growth is framework retention (the FD retention's memory analogue) or a library leak is
  open work the run hands back.
- **Race clock semantics (4.2):** the structural halves pass on the device (the re-arm edges
  complete; the survived field is unpolluted).  The clock halves answer: **the rebuilt
  mechanism does not play on** — position 0 µs after recycle-during-playback, −1 µs after
  recycle-during-seek, where the device assertions expect advance.  Reproduced verbatim
  with the screen held awake.  The spec's re-bind 后按新表面继续 / 位置仍正确 scenarios are
  met on structure and NOT met on the clock.
- **Speed pace effect (3.3/4.2):** Sonic's shipping path runs green on arm64 — the pace test
  (no cross-talk) passes, destroy is clean, and the 2026-11-07 per-channel-unit fix in
  audio.c holds (the 21:16 SIGSEGV at the live track switch's sonicDestroyStream — the
  smashed chunk header — does not recur).  The quantitative pace clause (the 10-minute
  1.5x drift) stays with the demo/long-run.
- **Hardware data paths (2.3):** on the DEL-AL20 BOTH ladders pass (AVC and HEVC — the
  emulator had HEVC failing at create), and BOTH hardware asks still FALL BACK: the
  first-buffer probe does not pass on the device either.  The data path — app-addressable
  buffers — is what fails, on both machines, for different reasons.  The software control
  and the fallback-completes contract both hold.
- **Direct two-path screenshot (5.5):** 3/3 green on the device — the fallback path
  byte-for-byte vs the reference tool, the GL center byte-exact, and the same-fixture direct
  check within the mean ≤ 8/255 tolerance (the orientation diag confirms the real driver
  answers top-down; the mean's own number hit a log-format bug this run — the 6.5/255
  measured 2026-11-02 stands).

**The live-reconfiguration theme.** The race clocks, the live track switch, the clarity
switch and the live switch+seek event alignment all fail the same way on the device and all
passed on the emulator: **live reconfiguration during playback does not fully resume on real
hardware** — the passthrough let these through; the real driver does not.  Recorded as the
device's answer; the fix is open work this run hands back.

**Suite ledger.** Full suite on the device, screen held awake: **67 pass / 10 fail / 8
error** (the emulator's 85/85 keeps its meaning).  Of the 18, eight are the genuine answers
above; ten are cascade — a failing test throws at its assertion and skips its own destroy,
the native registry fills, and the tests behind it die with "registry full / playback
already running".  Every cascade victim passes standalone (Screenshot 3/3, MultiInstance's
non-race 3/5); the per-class standalone results are the authoritative per-test record.
Test hygiene (cleanup before the assertion, or a per-test reset) is open work.

**Audio golden (2.2).** golden.mp4's audio stream diverges from the baseline at frame[7]
on arm64 (stable across runs, same got/want) — the baseline was generated by the native
x86 build; arm64's audio decoder answers differently from frame 7 on.  Recorded.

**Demo one-click regression (5.3) on the device, with the tester's credential** (mickey on
the Mac bed — the bed MOVED here 2026-11-07; the Windows box at .208 is off; the password
is the tester's and never committed): local ✓ (2,928,004 µs), HLS ✓ (2,945,011 µs),
**smbp ✓ (2,972,018 µs) — the D3 libsmb2 bridge end-to-end on real hardware**; https
recorded failed (-5, the device network's TLS to the Google fixture); rtmp (-99) and rtsp
(-111) answer connection-class errors — the compiled-in proof; the old smb:// prefix answers
the error that names smbp:// ✓.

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

| 功能面 | 模拟器 (2026-11-02) | 真机 DEL-AL20 (2026-11-07/08) | evidence |
|---|---|---|---|
| 探测/依赖/ffmpeg 命令 | green | green | FfMain; the 5.4 clean-env run |
| 解封装/解码 golden | green | demux green; decode green on video fields, **audio frame[7] checksum diverges** (arm64, stable) | GoldenDemux / GoldenDecode |
| 硬件解码 ladder | falls back here | both ladders PASS; **both asks still fall back** (the first-buffer probe — the data path fails here too) | the codec inventory + the device run |
| 渲染主路径 (GL, 三模式) | green | green | the renderprobe green pixel; the demo's per-mode screenshots (2.4); the garbled-testsrc passthrough caveat stands |
| RGB 回退路径 | green | green (standalone; cascade in the full run) | byte-for-byte vs the reference tool (Screenshot.test) |
| 截图 (render-pipeline 截图) | CLOSED 2026-11-02 | **3/3 green** — fallback byte-for-byte, GL center byte-exact, two-path direct within mean ≤ 8/255 (diag confirms top-down) | the verb is async (the loop answers through the request pattern — a paused loop parks and never answers on its own); the answer fires on the draw, right before the swap; the fallback path byte-for-byte; the GL path byte-exact where a context is free — on this emulator the list stage holds the ~1-2-context ceiling, so the GL leg records the refusal; the direct two-path same-fixture check ran on the device |
| 音频 / 音画同步 | green | AudioTrack green; **live track switch fails** (the clock does not continue) | AudioTrack; the clocks; the 5.3 audio-anchor fix |
| 变速 (Sonic) | inert here | **green** — the shipping path on arm64; the 2026-11-07 per-channel fix holds, destroy clean | the pace test (no cross-talk); the 21:16 SIGSEGV does not recur |
| 字幕 | green | SubtitleGolden green; **live switch+seek events fail** | SubtitleGolden / Subtitles |
| 清晰度切换 | green | **position not continuous** (the switch test fails) | ClaritySwitch |
| 手势 / 控制面板 / 断点 / 加载 | green | green | GestureInjection; the panel tests (the 截图 entry wired this session); Breakpoint 6/6; the loading hysteresis |
| 多实例 / 列表 / 存活边界 | green | structure green; **race clocks fail** (the rebuilt mechanism does not play on); **RSS fails**; the rest green (cascade victims pass standalone) | MultiInstance / ListScene / Concurrency; the 100-cycle + RSS clauses |
| 协议面 (HTTP/RTMP/RTSP/本地/smbp/HLS) | green | the demo one-click: local/HLS/**smbp** play through (the Mac bed, mickey); https -5; rtmp/rtsp connection-class proofs; smb:// names smbp:// ✓ | ProtocolRegression 7 legs; the demo one-click (5.3) |
| 内核边界 / 面板门 | green | green (the one cascade victim passes standalone) | KernelA 4/4 |
| 打包 (ohpm) | green | emulator-only record (the device run does not re-do the ohpm env) | the 5.4 clean-env |

The device column's honest bottom line: the emulator's 85/85 keeps its meaning, and the
device's full suite is 67/10/8 — eight genuine answers (the live-reconfiguration theme, the
RSS clause, the audio golden divergence) and ten cascade (test hygiene; the per-class
standalone results are the per-test record).  The full ledger, the harness facts and the
demo run are in the Device-run results section above.
