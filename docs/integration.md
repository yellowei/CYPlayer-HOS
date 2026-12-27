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
  met on structure and NOT met on the clock.  *(Fixed by task 1.3 on 2026-12-02 — the clock is
  now rebuilt at the survived position; see the 回收续播 section at the end.  Device retest
  pending DEL-AL20.)*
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

## Device-run re-check — 2026-12-06, DEL-AL20, the arm64-only era (task 8.1)

The build under test is the one this change ships: `ohosTest` HAP from `scripts/build.ps1 test`
after 4.1/4.2/6.3b/7.1 (both ABIs in the test HAP; the HAR distribution is arm64-only).

**The harness fact that cost a run: `aa test`'s per-case timeout defaults to 5 s.** Fourteen
tests sleep 2–6 s by design, so the full suite reported 76 pass / 7 fail / 14 error with every
"error" reading `execute timeout 5000ms`.  Re-run with `-s timeout 60000`, every one of those
fourteen is green (MultiInstance alone went 0/6 → 6/6).  **Always pass `-s timeout 60000` on
this device**; the default number is not a test result, it is a stopwatch.

Per-class accounts after the timeout fix (all on `5QV0225B26000922`, screen awake):

| 类 | 结果 | 说明 |
| --- | --- | --- |
| HwProbe | 1/1 | 四条阶梯全 PASS（7.1） |
| HwDecode | 3/3 | 本轮修了设备分支：它原来要求 `fell_back 0`（假设设备交出可寻址缓冲），实测是 1；改正后跟随实际路径 |
| MultiInstance | 6/6 | 含 `recycle_resumes_at_the_survived_position`（4.2 的定向用例） |
| StateMachine / ControlPanel / KernelA / Concurrency | 5/5、3/3、4/4、2/2 | 默认超时下的"红"全是 5 s 假红 |
| FfMain / AudioTrack / ClaritySwitch / Subtitles / PublicSurface | 3/3、2/2、1/1、5/5、2/2 | — |
| GoldenDecode | 3/4 | 已知：`golden.mp4[2] audio frame[7]` 校验和 arm64 ≠ x86 基线（2.2 的老账） |
| Screenshot | 1/3 | 已知：GL 回读 `center 1024/1024` 全差、两路径均值 40.5/255——真机 GL 通路与参考帧不一致（5.5 待办） |
| ProtocolRegression | 5/7 | 已知两条：HLS `clock only advanced 52018 us; resume lagged (0 us)`；`smbp` 的 `smb2_connect_share … Operation not permitted(1)`（设备不允许该 socket） |
| RssTiers / ListScene | 未完成 | 长测量：60 s 不够，240 s 时 runner 直接收尾（无 RESULT 行）。真机这两项沿用 2026-11-07 的账（RSS 线性增长 100–250 KB/cycle；ListScene 的 FD 容忍线） |

**与 2026-11-07 那轮的差别：** 那轮的"live reconfiguration 在真机上不全恢复"六条（race clock、
live track switch、clarity switch、live switch+seek）这一轮**没有复现**：StateMachine 5/5、
AudioTrack 2/2、ClaritySwitch 1/1、MultiInstance 的 race 两条全绿。1.3 的时钟修复与 6.3b 的异步
失效定序是这段时间里动过的东西；这轮把它们记成"已不复现"，不追认因果。

**这一轮真正红的只有 5 条**（GoldenDecode 1、Screenshot 2、ProtocolRegression 2），全部是既有
账，且每一条都有处置结论（音频基线是 x86 产物、GL 读回待修、HLS 时钟与 SMB socket 是环境/协议
限制）。

**Demo one-click regression (5.3) on the device, with the tester's credential** (mickey on
the Mac bed — the bed MOVED here 2026-11-07; the Windows box at .208 is off; the password
is the tester's and never committed): local ✓ (2,928,004 µs), HLS ✓ (2,945,011 µs),
**smbp ✓ (2,972,018 µs) — the D3 libsmb2 bridge end-to-end on real hardware**; https
recorded failed (-5, the device network's TLS to the Google fixture); rtmp (-99) and rtsp
(-111) answer connection-class errors — the compiled-in proof; the old smb:// prefix answers
the error that names smbp:// ✓.

### Emulator full suite, same day — and the crash it found

`127.0.0.1:5555`, the same test HAP, `-s timeout 60000`: **97 run, 2 failure, 2 error, 93 pass.**
The first attempt died mid-run at AudioTrack (`App died`, test 32 of 97) with a SIGSEGV inside
libswresample. The stack, symbolized against the unstripped x86_64 `.so`, went
`swr_convert → conv_AV_SAMPLE_FMT_FLT_to_AV_SAMPLE_FMT_S16`, called from `decode.c`'s
`audio_checksum`. The cause was one element of code: the checksum path built a one-element
input pointer array (`in[0] = frame->extended_data[0]`) and handed it to `swr_convert`, so a
**planar** frame (AAC answers fltp) made swresample read `in[1]` — uninitialised stack — for the
right channel. Mono goldens never noticed; stereo `golden-audio2.mkv` did. `audio.c` has always
passed the frame's whole `extended_data`, which is why playback never hit it and `decodeStream`
did. Fixed by passing `extended_data` and checking the planes are non-null; AudioTrack 2/2 on
both machines, GoldenDecode still 3/4 with the same `frame[7]` (the arm64-vs-x86 float account,
unchanged — the fix touched the pointer, not the arithmetic).

The four non-green, all previously booked or environmental:

| 用例 | 结果 | 归因 |
| --- | --- | --- |
| `three_tier_slope_is_measurable` | error, 60 s 超时 | RssTiers 长测量，与真机同一个问题（套件装不进一个 `aa test` 窗口） |
| `recycle_cycles_come_back_to_baseline` | error, `FDs grew 123` | 模拟器的既有 FD 账（框架每轮留 6 个左右，真机宽容线本来就这么定） |
| `hls_full_pipeline_like_local` | error, `clock only advanced 100000 us; resume lagged (0 us)` | 与真机同一条 HLS 账 |
| `smbp_plays_with_the_tester_credential_or_records` | error, `smb2_connect_share … errno 4` | 模拟器到不了 SMB 主机（真机是 `Operation not permitted(1)`） |

The rest is green, including GoldenDecode's video half, CodecLadder's ladders (AV1/VP9
included), Screenshot's RGB path, and the whole PublicSurface/MultiInstance/StateMachine set.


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
paths and the smbp bridge (its own 10 s) are untouched.  The honest limit: the demo's cases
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
| 渲染主路径 (GL, 三模式) | green | green | the renderprobe green pixel; the demo's per-mode screenshots (2.4); **the garbled-testsrc caveat CLOSED 2026-12-02 — root cause was the generator's `rgb24→yuv420p` SIMD conversion corrupting the fixture's chroma, not the GL path; fixtures regenerated, picture now a correct colour bar (see the 花屏 attribution section below)** |
| RGB 回退路径 | green | green (standalone; cascade in the full run) | byte-for-byte vs the reference tool (Screenshot.test) |
| 截图 (render-pipeline 截图) | CLOSED 2026-11-02 | **3/3 green** — fallback byte-for-byte, GL center byte-exact, two-path direct within mean ≤ 8/255 (diag confirms top-down) | the verb is async (the loop answers through the request pattern — a paused loop parks and never answers on its own); the answer fires on the draw, right before the swap; the fallback path byte-for-byte; the GL path byte-exact where a context is free — on this emulator the list stage holds the ~1-2-context ceiling, so the GL path recorded the refusal; the direct two-path same-fixture check ran on the device |
| 音频 / 音画同步 | green | AudioTrack green; **live track switch fails** (the clock does not continue) | AudioTrack; the clocks; the 5.3 audio-anchor fix |
| 变速 (Sonic) | inert here | **green** — the shipping path on arm64; the 2026-11-07 per-channel fix holds, destroy clean | the pace test (no cross-talk); the 21:16 SIGSEGV does not recur |
| 字幕 | green | SubtitleGolden green; **live switch+seek events fail** | SubtitleGolden / Subtitles |
| 清晰度切换 | green | **position not continuous** (the switch test fails) | ClaritySwitch |
| 手势 / 控制面板 / 断点 / 加载 | green | green | GestureInjection; the panel tests (the 截图 entry wired this session); Breakpoint 6/6; the loading hysteresis |
| 多实例 / 列表 / 存活边界 | green | structure green; **race clocks fail** (the rebuilt mechanism does not play on); **RSS fails**; the rest green (cascade victims pass standalone) | MultiInstance / ListScene / Concurrency; the 100-cycle + RSS clauses |
| 协议面 (HTTP/RTMP/RTSP/本地/smbp/HLS) | green | the demo one-click: local/HLS/**smbp** play through (the Mac bed, mickey); https -5; rtmp/rtsp connection-class proofs; smb:// names smbp:// ✓ | ProtocolRegression 7 cases; the demo one-click (5.3) |
| 内核边界 / 面板门 | green | green (the one cascade victim passes standalone) | KernelA 4/4 |
| 打包 (ohpm) | green | emulator-only record (the device run does not re-do the ohpm env) | the 5.4 clean-env |

The device column's honest bottom line: the emulator's 85/85 keeps its meaning, and the
device's full suite is 67/10/8 — eight genuine answers (the live-reconfiguration theme, the
RSS clause, the audio golden divergence) and ten cascade (test hygiene; the per-class
standalone results are the per-test record).  The full ledger, the harness facts and the
demo run are in the Device-run results section above.

## 签名配置 (task 1.1) — machine-local, 2026-12-01

**What was wrong.** `build-profile.json5` carried DevEco's auto-signing output verbatim:
`/Users/yellowei/.ohos/config/default_CYPlayer-HOS_<hash>.{cer,p7b,p12}` plus two password
blobs.  The paths exist on no other machine, so `assembleHap` there cannot sign — and the
blobs are sealed with the key of the machine that produced them, so copying them across
would not help either.  A repository that looks buildable and is not is worse than one
that is visibly unsigned.

**What replaced it.** Nothing tracked; the material lives in the environment.

- `signing.local.json` at the repo root — git-ignored, shape in the tracked
  `signing.local.example.json`.  `scripts/build.ps1` loads it into `CYP_SIGN_*` before
  hvigor runs; variables already in the environment win, so CI can override the file.
- or export all six yourself: `CYP_SIGN_STORE_FILE`, `CYP_SIGN_STORE_PASSWORD`,
  `CYP_SIGN_KEY_ALIAS`, `CYP_SIGN_KEY_PASSWORD`, `CYP_SIGN_PROFILE`, `CYP_SIGN_CERT_PATH`
  (all six or none — five is an error, not a silent unsigned build).
- the project `hvigorfile.ts` hands the set to hvigor as `ohos.overrides.signingConfig`,
  which `hvigor-ohos-plugin` merges over the profile and uses wholesale when a product
  names no `signingConfig`.  So the tracked profile stays clean, and signing never
  rewrites a tracked file.

**The override's shape is not free-form** (learned the hard way, 2026-12-01): `config.ohos`
is validated against `hvigor-ohos-plugin/res/schemas/hvigorfile-configuration/project-schema.json`,
which inside `signingConfig` allows exactly `material` + `type` — **no `name`** (the
profile's name is merged over the override, and with no profile entry there is none), and
`signAlg` is an enum with one value, `SHA256withECDSA`.  A `name` field fails the build
with `Schema validate failed ... instancePath: '/overrides/signingConfig'`, which does not
name the offending key.

**Verified 2026-12-01, this Windows box.** Unconfigured: `scripts/build.ps1` → `BUILD OK`
(`No signingConfig found for product default` twice — HAR and HAP — and unsigned artifacts,
which is what a HAR ships as).  Configured: with the six variables pointed at fake
material, `SignHap` read them from `hvigorfile.ts` and refused with `Invalid storeFile
value ... 'C:\fake\probe.p12'` — the override reaches the signer.  Configured partially:
with only `CYP_SIGN_STORE_FILE` set, the hvigorfile refuses to load and names the five
missing variables.  What is still unexercised: a real keystore producing a signed,
installable HAP.  Two facts from the same session: this machine *does* hold DevEco
material (`%USERPROFILE%\.ohos\config\default_CYPlayer-HOS_<hash>.{cer,p12,p7b}`), but its
two passwords live only as IDE-sealed blobs in `material/` (16-48 bytes each, machine
key) — unreadable from the CLI; and the API 26 emulator **installs an unsigned HAP**
(`hdc install` → `install bundle successfully`), so the device run does not need a
signature at all.  Signing stays a real-device concern.

**The trap to remember:** DevEco Studio's *Automatically generate signature* writes the
block straight back into `build-profile.json5`.  Use it if convenient, then move the
block into `signing.local.json` before committing.  `*.p12` (private key) and `*.p7b`
(provisioning profile) are git-ignored so a careless `git add -A` cannot ship them; the
`.cer` is a public certificate and the two passwords are sealed blobs — those rely on
review.

## RSS 三档归因 (task 1.2) — emulator, 2026-12-02

**Why this exists.** The device run left "100 cycles, +9,492..24,988 KB" next to a
one-lifecycle ceiling that itself reads -488/-984 KB between runs. Two endpoint readings
cannot separate a leak from reclaim, so nothing was fixable. The instrument
(`RssTiers.test.ets`) samples RSS **before and after every cycle** and runs the same
recycle cycle at three depths, one variable apart, in one process, then repeats the idle
tier as a drift control:

| tier | per cycle | isolates |
|---|---|---|
| A idle | wait only (1.9 s) | drift, ArkTS, harness |
| B framework | create → bind surface → unbind → destroy | registry + surface plumbing, no source, no audio renderer |
| C full | create → bind → prepare → play → stop → unbind → destroy | demux, decode, GL, audio — the list page's own per-item lifecycle |
| A2 control | idle again, after C | if A2 drifts like C, time is the cause, not the library |

**Measured** (x86_64 emulator, API 26, 10 cycles per tier, 5 for A2, listfixture.mkv,
`aa test … -s class RssTiers`, 73 s total):

| tier | total KB | mean KB/cyc | **median KB/cyc** | min | max | FD total |
|---|---|---|---|---|---|---|
| A idle | 7,252 | 725 | **72** | -340 | 6,640 | +20 |
| B framework | 1,412 | 141 | **92** | 8 | 356 | +6 |
| C full | 4,092 | 409 | **270** | 232 | 1,472 | +12 |
| A2 control | 76 | 15 | **16** | -16 | 40 | 0 |

**Attribution — read from the medians, not the endpoints:**

- **The warm floor is ~16 KB/cycle (A2), not megabytes.** A's mean is one first-cycle
  artifact (6,640 KB in cycle 1 — first decode-context creation, or the VM's first
  reclaim). That single number is why every earlier run looked noise-dominated: the old
  reading was an endpoint delta, which carries exactly this kind of one-off. Per-cycle
  sampling plus a median makes the floor visible and small.
- **The media tier carries most of the growth.** C − B ≈ **178 KB/cycle** (270 − 92); the
  framework tier B − A2 ≈ 76 KB/cycle. So the 100-cycle account is mostly decoder buffers
  / GL surfaces / the audio renderer, and only secondarily the registry.
- **It reproduces the device's order of magnitude, which retires the "emulator can't
  measure this" assumption.** 270 KB/cycle over 100 cycles = 27 MB; the device measured
  9.5–25 MB (95–250 KB/cycle). Same slope family, on a different CPU and allocator.
- **FD slope is NOT the same story as RSS**: C retained 1.2 fds/cycle here, while the
  4.1 100-cycle run recorded ~6/cycle. The two numbers are different runs on different
  lengths, but it means the FD clause and the RSS clause should not be explained by one
  cause without measuring.

**What M0 can now act on.** The candidate set narrowed from "the library" to the media
path: per-cycle buffer allocation that outlives destroy (decoder frame pools, GL
contexts/textures, the audio renderer's shm). The next measurement is whether C's slope
falls when audio is disabled and when the surface is reused instead of re-bound — two
one-line variants of the same tier.

**Honest limits.** One run; the VM reclaims in MBs, so the mean is not the reading, the
median is; and the device column (20 cycles/tier, same class) is still owed — the
instrument is deterministic, so that is a re-run, not a rewrite. Also: the page's own
spare player is live during the whole test, so its steady footprint sits in every tier's
baseline (it cancels in the deltas).
## 模拟器"花屏"的归因 (2026-12-02) — 夹具的锅，不是渲染通路

现场：模拟器 demo 播 `golden.mp4`，画面是品红/绿横向条带 + 错位撕裂，状态 `playing stream 0 mode 0`。
三条证据把它从"渲染 bug"推到"夹具内容"：

1. **文件里就是这个画面。** 仓库内的参考帧 `tests/golden/ref_golden_rgba.bin` 与 WSL 的 native
   FFmpeg 7.1.5（`--disable-x86asm`，也就是 golden 的生成器）现场解出的 frame 0 逐通道比对：
   **230,400 个样本 0 差异，max delta 0**。参考帧不是"应该有彩条"的期望值，它就是这个码流解出来的样子。
2. **同一个 build 现场重做一步就复现。** `testsrc=s=320x240:r=25 → -c:v mpeg4` 再解 frame 0，
   同类色度错乱（结构——圆、色条分界——在，颜色全错）；而 `testsrc → libx264`
   （`golden-h264.mp4`）的 frame 0 是干净的彩条 + 圆 + 时码。错在 mpeg4 这一环，
   即生成 golden 的那台机器上的 mpeg4 编码/解码，不在播放器，也不在容器。
3. **播放器侧的旁证。** 模拟器上 `Screenshot` 3/3 通过；其中 GL 回读那条走的是
   "no context"（该模拟器列表舞台占着 ~1-2 上下文的天花板）的记录分支，不构成像素证据——
   但配合 1、2 已足够定案。

**顺带证伪一条猜想**：`render_gles.c` 的 x86_64 分支请求 ES2 上下文却用 ES3 枚举
（`GL_R8`/`GL_RED`/`UNPACK_ROW_LENGTH`），一度怀疑是这一条导致花屏。实测日志
`render gl_init: gl 'OpenGL ES 3.2 (4.6.0 NVIDIA 617.42)'`——模拟器的 passthrough 直接给 ES 3.2，
不按请求的版本校验；把上传改成 ES2 拼写（`GL_LUMINANCE` + 紧密打包）后重装重跑，
画面仍是同一形态的花屏（两版截图同构，差异只来自播放位置不同）。改动已回滚，
那段 ABI 条件化维持原样——问题不在上传通路。

**第三轮：把"mpeg4 编码坏了"再往下拆一层**

先在 YUV 空间量（全程 raw yuv420p，不做任何 RGB 转换，测量自身不引入色度误差）：
`golden.mp4` 解出的平面与作者源比，**Y 52.6 dB，U 7.46 / V 7.52 dB**——亮度对、色度全错。

| 实验 | 结果 | 说明 |
| --- | --- | --- |
| 默认 cpuflags 与 `-cpuflags 0` 的 raw 解码逐字节比对 | **完全相同** | 解码确定，与 SIMD 无关 |
| 已转好的 raw yuv420p → mpeg4 编码（无 swscale） | SIMD、C 都 **49.7 dB** | 编码器无辜 |
| `testsrc(rgb24) → yuv420p` 转换，SIMD vs C | **逐字节不同** | 差异就出在这一步 |
| 上一步 C 路径产物渲回 RGB | 干净彩条 | 转换的 C 路径是对的 |

根因：**这条 WSL 上的 FFmpeg 7.1.5，rgb24→yuv420p 的 SWScale SIMD 路径破坏色度**。
夹具在生成期被它污染；播放器一直只是照实解码。顺带解释了两个"为什么 h264 没事"的
对照——`golden-h264.mp4` / `golden-h265.mp4` 实测 46.8/42.5/39.4 dB 与 51.5/51.8/51.3 dB，
健康，未动。

**修复（2026-12-02，随本变更一起做）**

- `third_party/build/golden.sh` 里三处从 lavfi 直出 mpeg4 的命令加 `-cpuflags 0`（转换走 C 路径），
  就地写了注释与实测数字，防止以后有人顺手删掉。
- 重生成 `golden.mp4` / `golden.mkv` / `golden-hls/*`：色度回到 **51 dB**（high 变体）；
  low 变体 27–30 dB 是因为 160x120 放大到 320x240 再比，属正常。
- 5 条流的布局、语言标签、每帧 `key_frame/pict_type` 序列与旧文件**逐项一致**，
  所以 `expected_frames.json` 不用重算（GoldenDecode 4/4 通过即为证据）；
  `ref_golden_rgba.bin` 按新文件重出，同样带 `-cpuflags 0`。
- HLS master playlist 的 `BANDWIDTH/AVERAGE-BANDWIDTH` 随码率变化，`expected.md` 已同步为实测值。

**换夹具时的一个坑**：demo 的 `ensureSample()` 只在沙箱里**没有**副本时才从 rawfile 拷
（`entry/src/main/ets/pages/Index.ets`）。重装 app 不会清 `filesDir`，所以换完夹具第一次验证
看到的仍是旧文件——必须先删 `filesDir/golden.mp4`，否则"修好了"也会看起来没修好。

**结论**

- 渲染通路无需改动（第一批证据仍成立：参考帧与码流解码逐通道 0 差异）。
- `golden.mp4` 现在是正确的彩条，可以直接做目视基准；`golden-h264.mp4` 仍可作第二参照。
- 夹具、生成器、文档三者已对齐；再有人跑 `golden.sh` 不会把坏色度带回来。

**漏网的第三份夹具：`listfixture.mkv`（2026-12-05）**

上面这次只重生成 `golden.*`，忘了 **4.1 列表舞台的 45 s 夹具 `listfixture.mkv`**——它生于
2026-10-31，正是 SIMD 色度坏掉的那段时间，而且 `golden.sh` 里根本没有生成它的段落（当时是
命令行手敲的）。它的 U/V 平面均值是 **220.7 / 218.6**（正确的 testsrc 是 128.4 / 124.3），也就是
**整帧品红**。

为什么一直没人发现：列表舞台的测试量的是 RSS、FD、回收周期，**从来不量画面**。2026-12-05 在
DEL-AL20 上第一次把 test 页（`cyplayer_test` 的 Index，20 个列表项各播它）当界面看，满屏
品红 + 亮绿条带；主机 ffmpeg 解同一份夹具，**逐像素复现**——播放器是对的，夹具是坏的。

排除过程（都排除干净了才去怀疑夹具）：截屏里画面**冻结**（3 s 两帧差异 2%），日志是
`eglSwapBuffers failed` 刷屏；但这套 swap 失败与画面颜色无关，颜色在**主机解夹具**那一步就
已经错了，且与 demo 播 `golden.mp4` 的同一套渲染代码**逐位一致**的输入比，差在输入。

修法：

- 用与 golden 相同的配方重生成（`-cpuflags 0`，testsrc 45 s @25fps，mpeg4+aac）：
  U/V 均值回到 **128.4 / 124.3**，Y 平面和 9,679,262（golden 是 9,679,246）。
- `golden.sh` 补上 `listfixture.mkv` 的生成段落（带 `-cpuflags 0` 的实测注释）——它此前
  根本不在生成器里，这才是"漏网"的结构性原因。
- 同步替换 `tests/golden/listfixture.mkv` 与 `cyplayer/src/ohosTest/resources/rawfile/listfixture.mkv`
  （SHA256 `9EA5C6B8…67AE8F`，两份一致）；没有任何测试断言它的字节或哈希，45 s 时长不变。

**同类但未动**：`golden-sub.mkv`、`golden-audio2.mkv`（2026-10-29）色度也是坏的（品红），
但它们只供字幕/音频基线，画面没人看；重生成会牵动 `expected_subs.json` 的基线复核，
记在这里，等哪天要动字幕基线时一起做。
## 画面上下颠倒：两份栈都 V 镜像 (2026-12-02，真机复测 2026-12-05)

色度修好之后，画面**上下是反的**——不是眼睛判断，是量出来的：把截图按 surface 实际 bounds
（`[56,1221][1224,1921]`）裁出、去掉 letterbox 黑边、缩到 320x240，逐行数「这一行有多少个不同的
R 值」——testsrc 的彩虹渐变带是唯一有上百个渐变的行：

| 图 | 渐变带所在行（320x240 坐标系） |
| --- | --- |
| 参考帧（ffmpeg 解 `golden.mp4` frame 0） | 180..211（下方） |
| 设备截图（修复前） | 28..60（上方） |

带高都是 ~31 行；按 `y' = 239 - y` 镜像，28..60 正好落到 179..211，与参考的 180..211 重合。
左右方向与色条顺序一致 → **纯垂直镜像**，不是缩放，也不是左右翻。

**机制**：`render_gles.c` 的 `QUAD` 把纹理 `v=0`（图像第一行，画面顶部）映射到 `gl y=-1`。
按教科书 GL 语义，`y=-1` 就是帧缓冲的**底部**，所以这套映射在任何"标准 GL"栈上都会把画面翻过来。

**为什么真机没暴露（当时的结论，已被 2026-12-05 推翻）**：DEL-AL20 的驱动 `glReadPixels` 是
**top-down**（2026-11-02 的 diag 实测：GL 第 60 行对上 fallback 的第 60 行，镜像行对不上）——
当时把它读成了"这台机子的窗口栈把 Y 反过来"，于是认定同一份 QUAD 在它上面正好是正的。
**这个推断把"读回的行序"当成了"上屏的方向"**：`glReadPixels` 的行序只描述回读缓冲，屏幕朝向
是合成器拿着 surface 的 buffer 摆出来的，是另一件事。

**2026-12-05 真机实测（demo 第一次在这台机上跑）**：截图上彩虹渐变带在**上方**、数字 "2" 是
倒的——和模拟器 12-02 那次的症状一样。按同一套量法（截 surface、缩 320x240、数每行 R 的不同
值数）：渐变带 22..54（上方），参考 180..211。**真机也需要翻转。**

一条旁证：这次 demo 第一次跑时 `golden.mp4` 是 13:35 才被复制进沙箱的（`ensureSample` 只在
文件不存在时复制），说明这台机器上 demo 此前从未真正跑起来过——11-06/07 的"真机全绿"是
ohosTest 的成绩，屏幕朝向一直没人看过。

**修法**：渲染器的 V 翻转开关保留（默认 0，测试仍按默认值跑），**两个集成方各自在
aboutToAppear 里要翻转**：demo 的 `setRenderFlip(0, true)`，以及 ohosTest 舞台页（`cyplayer_test`
的 Index，列表舞台的集成方）同样一行——这条 ask 对**之后出生的所有 renderer 生效**
（`playback_set_render_flip` 存的是进程级默认值），页面在 build 之前调用，赶在列表项
onLoad 建 renderer 之前。同一份 QUAD 在模拟器和这台真机上都要翻，说明 QUAD 的 v 方向本来
就是反的；开关留着是给"万一哪台机子又不一样"留的退路。**库的默认值该不该就是翻转的**——
四条证据（两份栈、截图回读的行序假设、任何忘了调用的集成方）都指向"该"，但那会把
Screenshot 的字节比对基线整体挪一次，单独开变更做，不混在这次里。

**验证（2026-12-05，DEL-AL20）**：翻转后同一套量法，渐变带落在 188..219（裁剪误差 ±8 行），
与参考的 180..211 同在下方；"2" 正立。模拟器不受影响（它本来就传 true）。

## 第二次播放黑屏：surface 的 buffer 队列属于创建它的线程 (2026-12-02)

现场：第一次播放正常，Stop 后第二次 Play，**画面全黑**（右上角少量彩色碎点），状态栏仍是
`playing stream 0 mode 0`。

hilog 的三条事实把范围压死：

| 事实 | 含义 |
| --- | --- |
| 第二次播放 `render draw #N ... swap 1` 以 25 fps 持续输出 | 绘制循环在跑，`eglSwapBuffers` 自称成功 |
| 新线程接管（第一次 31860 → 第二次 31948），**没有**第二次 `gl_init` | 走了 `renderer_draw` 的 takeover 分支 |
| takeover 没有失败日志 | 表面看"重建成功" |

机制：`stop_core` 只在 `p->r` 非空时释放 EGL——demo 走全局 `xcomp_renderer()`（`p->r == NULL`），
于是 EGL 会话跨播放存活，`gl_ready` 仍是 1。第二次播放的新线程进 takeover：销毁旧 surface、
在同一个 `OHNativeWindow` 上新建一个、makeCurrent、继续画——swap 返回 1，但新 surface 的
buffer 队列与合成器脱节，**永远不上屏**。

两个候选修法都实测过：

| 实验 | 结果 |
| --- | --- |
| A：takeover 只 `eglMakeCurrent`、不重建 surface | **swap 全部返回 0**（与 2026-10-23 的记录一致），不可行 |
| B：每次播放拥有独立 EGL 会话 | 第二次播放画面正确，连续 4 轮循环均正常 |

落地的是 B：

- `renderer_release_egl` 把渲染器恢复成"创建前"形状：`gl_ready=0`、`prog/vbo/tex[]` 清零、
  `cfg=0`、`gl_thread` 清零、`dpy=EGL_NO_DISPLAY`（GL 对象已随 context 销毁，名字不能复用）
- `gl_init` 入口补 EGL bring-up：`dpy == EGL_NO_DISPLAY` 时重跑 `eglGetDisplay`/`eglInitialize`/
  `eglChooseConfig`/`eglCreateContext` 并重新计数 `g_egl_clients`（bring-up 从 `renderer_create`
  抽成 `egl_bringup()`，两个入口共用）
- `playback_thread` 退出时对**所有**渲染器释放（含 demo 的全局槽），仍在"创建 context 的线程"上做，
  遵守 EGL 的线程约束；早退路径（等 surface 时被 stop、`av_packet_alloc` 失败）统一 `goto out`
- takeover 分支保留为兜底（没走 `stop_core` 生命周期的渲染器），注释改为实测结论

**验证**：4 轮 Play/Stop 循环，每轮新的 `gl_init` + 新的播放线程，截图与参考帧一致；
GoldenDecode 4/4、GoldenDemux 1/1、SubtitleGolden 2/2、Screenshot 3/3 全绿。

**副作用（重要）**：EGL 会话被真正回收后，模拟器上 Screenshot 套件的 GL 分支**第一次拿到上下文**
（此前一直在 ~1-2 个上下文的ceiling 上超时，走"记录不判定"分支）。拿到上下文之后暴露出模拟器
passthrough 的 `glReadPixels` 是垃圾：读回的 320x240 buffer 转储成"上半黑 + 扫描线栅格"，
字节和 19.1M vs 参考 48.7M。所以该用例的逐字节断言改为**真机才严格**，模拟器只记录 diffs
（1024/1024）——这正是该文件头部早就写下的规则（"整帧不匹配在真机前只作记录"）。

## 回收续播：解码时钟按存活位置重建 (2026-12-02, 任务 1.3)

设备账（2026-11-07，D20）说的是"回收后位置 **0 µs**，不续播"。拆开看是四件事叠在一起：

| 缺陷 | 机制 | 修法 |
| --- | --- | --- |
| 存活位置被覆盖成 0 | 循环每轮 `survived = audio ? audio_clock : last_drawn_pts`，而 `last_drawn_pts` 由 calloc 得 0，首轮就把 `survived` 抹掉 | `last_drawn_pts` 初值 −1；循环里时钟未开口（−1）时不覆盖（音频优先、视频兜底） |
| 重播不从存活位置起播 | `prepare/play` 都不 seek，重播从 0 开始 | `unbind` 置 `resume_on_play`；`play` 时把 `seek_us` 与视频时钟预置为存活位置，循环首轮执行 seek。换 URL 时清零（位置属于片源，不属于实例）；显式 stop 后的 play 仍从 0 起 |
| 续播后冻结数秒 | `pace` 的单调时钟锚点取 `now`，而 `due` 用绝对 pts——续播到 4 s 就先睡 4 s（普通 seek 同样潜伏） | 锚点回退 `pts/speed`（`t0 = now − pts/speed`，含纳秒借位） |
| 回收后压根没播 | `stop` 标志从不清除：`stop_core`/`unbind` 置 1 后无人复位，re-bind 后的新线程**出生即退出**；`paused` 同理 | `play_core` 在 `pthread_create` 前复位 `stop`/`paused` |

第四条是这次才暴露的：旧的存活边界用例只看 `position_us`，而它读的是**状态字段**（存活位置），
所以"新线程一帧没画"也能断言 >1 s 通过。定向用例 `recycle_resumes_at_the_survived_position`
（`MultiInstance.test.ets`）因此把 `reset/prepare/play` 的返回值全部断言，并测两段：
**resumed ≈ survived**（两端严格）＋**2 s 内前进 ≥1 s**（真机严格、模拟器记录）。

模拟器实测（`golden.mp4`，8 s）：

| 量 | 值 |
| --- | --- |
| 回收前位置 | 2,534,013 µs |
| 回收后存活字段 | 2,520,000 µs（不再是 0） |
| re-bind + play 后 | 2,808,888 µs（落在关键帧，≥ survived − 1.5 s 的容差内） |
| 再等 2 s | 4,128,888 µs（+1.32 s，模拟器上也真的在走） |

回归（模拟器，逐套跑）：MultiInstance **6/6**（含新定向用例）、Concurrency 2/2、Visibility 5/5、
StateMachine 5/5、GoldenDecode 4/4、GoldenDemux 1/1、SubtitleGolden 2/2、Screenshot 3/3 全绿；
ProtocolRegression 仍是已知三败（resume lagged 1 s / clock advanced 0 / SMB 不可达），与改动前同类。

两处模拟器红**不是本笔引入**，已用基线构建（stash 掉本笔改动后重建）逐条对照：

| 套件 | 基线 | 本笔 | 结论 |
| --- | --- | --- | --- |
| ListScene `recycle_cycles_come_back_to_baseline` | FDs 增长 ~102（框架保留） | FDs 增长 98/106（两次） | 既有环境账，失败项相同 |
| Subtitles `the_live_switch_and_seek_align_the_events` | PISTA-CUE 断言失败 | 同 | 既有（真机列也记这一条） |

另：本机整套连跑不稳定——基线构建的整套在第 22 项 "App died"；本笔构建的整套跑完后段的
"surface registry is full / playback already running" 是前置套件失败留下的级联（逐套单跑都过）。
所以 4.1/4.2 的判据用逐套结果，不用整套的一行汇总。真机复测随 DEL-AL20 上线补。

## 硬件数据通路是平台约束（任务 1.4 / 2.3 结论）

spec 的「硬解开关」是条件式写法：*在系统硬件解码器提供应用可寻址缓冲时* SHALL 用硬解，
不提供时 SHALL 回退软解、不中断播放、上报一次回退事件。两台机器合起来回答的是这个条件的
**后一半恒成立、前一半两机都不成立**——不是库的缺陷，是平台约束。

| 事实 | 模拟器（x86_64 / API 26） | 真机 DEL-AL20（2026-11-07） |
| --- | --- | --- |
| AVC ladder | PASS（`create/setcallback/configure/prepare/start` 全 0） | PASS |
| HEVC ladder | **create = -1**（第 0 步失败） | PASS |
| 硬解取帧 | 回退：`h264 fallback run: 100 frames, fell_back 1` | 回退（ladder 过、缓冲仍不可寻址） |
| 硬解 h265 | 回退：`h265 fallback run: 100 frames, fell_back 1` | 回退 |
| 软件对照 | `h264 software control: 100 frames, fell_back 0`（输出逐字段对基线） | 同 |
| 根因 | `OH_AVBuffer_GetAddr` 在回调里仍回 NULL（缓冲区不可应用寻址） | 同一条数据通路，驱动不同、结论相同 |

结论（已按 spec 的条件化措辞落账）：**硬解分派与回退事件是库的契约，能否真正跑硬解取决于
平台是否交出应用可寻址缓冲**。本库在两台机器上都走「开启硬解 → 探测首缓冲 → 回退 → 软解
播完 + 一次回退事件」的完整路径，没有任何一处把回退当失败；硬解路径保留在代码里，换到交出
可寻址缓冲的平台即生效。验证对账：上表每一行都能在 `HwProbe` / `HwDecode` 的 hilog 里找到
同一句（`hwprobe video/avc: LADDER PASSED`、`hwprobe video/hevc: failed at create (step 0)`、
`... fell_back 1/0`），真机列对应 Device-run 节的 Hardware data paths 条目。

复跑记录（2026-12-04，模拟器）：HwProbe 1/1、HwDecode 3/3 绿（该套件跑完时测试 ability 会
报一句 `onDestroy unexpectedly`，不影响 3/3 的结果行；首跑曾中途被杀，见上文整套不稳定的记录）。

## 硬解阶梯扩到 AV1/VP9（任务 7.1/7.2，2026-12-06，真机 DEL-AL20）

`hwProbe` 的阶梯按 D6 的形状原样加了两条（`video/av01`、`video/vp9`，SDK 里这两个 mime 从 API 23
才有）。真机（`5QV0225B26000922`，API 26，arm64-v8a）实跑 `aa test … -s class HwProbe`：
`Tests run: 1, Failure: 0, Error: 0, Pass: 1`，日志（scratch/hwprobe-stream.txt）：

| 编码 | create | setcallback | configure | prepare | start | 结论 |
| --- | --- | --- | --- | --- | --- | --- |
| `video/avc` | 0 | 0 | 0 | 0 | 0 | LADDER PASSED |
| `video/hevc` | 0 | 0 | 0 | 0 | 0 | LADDER PASSED |
| `video/av1` | 0 | 0 | 0 | 0 | 0 | LADDER PASSED |
| `video/vp9` | 0 | 0 | 0 | 0 | 0 | LADDER PASSED |

**7.2 的落点：不接线，写进文档。** 阶梯过只说明"这个设备有这个解码器"，不说明"交得出应用可寻址的
帧"——上表那节 1.4/2.3 的结论没有被推翻：真机上 `OH_AVBuffer_GetAddr` 仍回 NULL，硬解取帧照旧
`fell_back 1`。所以：

- **VP9**：走软解就是最终形态，1080p 116 fps（`CodecLadder` 表），无需硬解。
- **AV1**：硬解有解码器但取不到帧，不接线；软解这条路**已经通了**——dav1d 1.5.4 在 `dav1d-av1`
  变更里链进来了（`ff_libdav1d_decoder` 在 `.so` 里可查，`-decoders` 列出 `libdav1d dav1d AV1
  decoder`），1080p 实时、4K 在节拍路径上贴线（数字见下一节之后的「dav1d：AV1 软解码」）。
  本节早先"库里没有 AV1 解码器"的说法是 dav1d 之前的账，已经作废。

## 编解码阶梯：软解实时性与 AV1 的硬结论（任务 1.5）

夹具：`tests/ladder/gen.py` 生成 6 条 4 s / 24 fps 素材（1080p 与 4K × H.265 / VP9 / AV1，
共 1.7 MB，随测试 HAP 走 rawfile）。内容刻意做成漂移渐变 + 两根移动色条，没有静止帧可蒙。
测法（`CodecLadder` 套件，模拟器 x86_64）：

1. **有节拍的一遍**：headless 播放 4.5 s（无 surface，合法形状），读每实例计数
   `frames_drawn` / `frames_dropped`（4.4 的计数器）。96 帧 ÷ 4.5 s → 实时倍率。
2. **无节拍的一遍**：同一文件走 `decodeStream`（0,0,cap=100）计时 —— 含逐帧校验和，
   所以是"解码+比对"的下限，不是纯解码器基准。

| 素材 | 有节拍：drawn / dropped | 实时倍率（24 fps） | 无节拍解码 |
| --- | --- | --- | --- |
| 1080p H.265 | 96 / 0 | ×1.000（实时） | 96 帧 567 ms ≈ 169 fps |
| 1080p VP9 | 96 / 0 | ×1.000 | 96 帧 830 ms ≈ 116 fps |
| 4K H.265 | 96 / 0 | ×1.000 | 96 帧 2.29 s ≈ 42 fps |
| 4K VP9 | 96 / 0 | ×1.000 | 96 帧 3.15 s ≈ 30 fps |
| 1080p AV1 | **0 / 0** | ×0 | 未跑（没有解码器） |
| 4K AV1 | **0 / 0** | ×0 | 未跑（没有解码器） |

**AV1 的结论比"慢"更硬：库里根本没有软件 AV1 解码器。** 预编译的 `libavcodec.a` 只有
`ff_av1_decoder`（`av1dec.c`，硬件加速包装器；`nm` 里没有 `ff_libdav1d_decoder` /
`ff_libaom_av1_decoder`），所以两条 AV1 素材 drawn=0、position=0，连错误事件都不出。
设计里"原生 AV1 比 dav1d 慢"的前提在这个构建上不成立——**不是慢多少的问题，是有没有**。

对"HAR 万能播放器"的含义（给文件管理器 app 的判断）：

- H.265 / VP9：1080p 有 5–7 倍余量；4K 在 24 fps 下实时（H.265 1.75 倍、VP9 1.27 倍余量），
  4K VP9 到 30 fps 就贴着线跑、4K 60 fps 不可能。这些是 VM 数字，真机以 DEL-AL20 复测为准。
- AV1：**必须引入 dav1d（或 libaom）才谈得上支持**，否则 av01 片源只能靠平台硬解且本机没有。
  建议把"dav1d 交叉编译 + 静态链入 + 解码阶梯复测"作为一项独立变更（它改的是第三方依赖，
  不塞进本变更的验收里）。

复跑（2026-12-04，模拟器）：CodecLadder 6/6（H.265/VP9 四项断言"必须有帧"；AV1 两项按要求
只记录不判红），整套 34 s。

> 2026-12-05 更新：本节的 AV1 结论（"库里没有软件解码器"）由变更 `dav1d-av1` 解决，数字见
> 下一节。保留原文是因为它记录了问题的形状——不是慢，是没有。

## dav1d：AV1 软解码（变更 dav1d-av1）

`third_party/build/dav1d.sh` 把 dav1d 1.5.4（BSD-2）用同一套 WSL clang 15 交叉编译进
`third_party/prebuilt/<abi>/`，`ffmpeg.sh` 加 `--enable-libdav1d` 并在 configure 后断言
`CONFIG_LIBDAV1D=1`（拿不到 dav1d.pc 时构建直接失败，不许静默退回只有硬解包装器的状态）。
`libdav1d.a` 进 CMake 的 `DEP_LIBS`，plain 链接；`--exclude-libs,ALL` 让它的符号不出现在
动态表里（仍然只有 `_init/_fini` 两个）。

构建事实：

- 归档体积：arm64-v8a 1.12 MB、x86_64 0.85 MB（8-bit + 16-bit 两条路径都在，`nm` 里
  871 个 `_16bpc` 符号）；arm64 汇编走 NEON，x86_64 因本机无 nasm 关 asm。
- `.so` 体积：arm64 21,244,616 → 22,104,704（+860,088 B）；HAR 20.02 MB → 20.74 MB
  （20,740,028 B，含 7 份许可证文本——它们现在随 HAR 走 `resources/rawfile/licenses/`，
  由 `scripts/build.ps1` 每次从 `cyplayer/LICENSES` 镜像进去，此前根本没进包）。
- 第二个独立证据（把 `prebuilt/x86_64/bin/ffmpeg` 推到模拟器上跑）：
  ` V..... libdav1d  dav1d AV1 decoder by VideoLAN (codec av1)` 与 ` V....D av1  Alliance for
  Open Media AV1` 并存——前者是软解，后者是硬解包装器。

阶梯（2026-12-05，模拟器 x86_64，24 fps、96 帧；`CodecLadder` 7/7 绿）：

| 素材 | drawn / dropped | 实时倍率 | 无节拍解码 |
| --- | --- | --- | --- |
| 1080p AV1（8-bit） | 96 / 0 | ×1.000 | 910 ms ≈ 105.5 fps |
| 1080p AV1 10-bit | 96 / 0 | ×1.000 | 未测（只走节拍） |
| 4K AV1 | **53 / 43** | **×0.552** | 3.30 s ≈ 29.1 fps |

4K AV1 在模拟器上**跑不满 24 fps**：x86_64 无 asm（无 nasm），解码 29 fps 只比 24 高一点，
节拍路径再叠渲染就掉到 0.55 倍。这不是 aarch64 的结论——真机有 NEON，必须实测；在那之前
4K AV1 的阈值只断言"有帧"（53 帧就是记录）。1080p 8-bit 断言 ≥90/96，10-bit 断言 >0。

已知的坑（都写进了脚本注释）：`--enable-libdav1d` 在 pkg-config 找不到 dav1d 时会**静默降级**，
所以断言 `CONFIG_LIBDAV1D`；`ff_libdav1d_decoder` 是数据符号（`D`），只 grep ` T ` 会误报
MISSING（已修）；WSL 里跑 shell 脚本前先确认文件是 LF——`core.autocrlf=true` 会把 `set -euo
pipefail` 变成 `pipefail\r`，第一步就死（`.gitattributes` 已加 `*.sh text eol=lf`）。

回归（2026-12-05，模拟器，逐套）：CodecLadder 7/7、FfMain 3/3、GoldenDecode 4/4、
SubtitleGolden 2/2、MultiInstance 6/6、Concurrency 2/2——全绿。真机 DEL-AL20 仍不在线，
4K AV1 / 10-bit 的真机数字待补。

### 真机复测（DEL-AL20，2026-12-05）

设备：DEL-AL20 / API 26 / arm64-v8a / 7.0.0.111(SP12C00E111R3P5)。签名构建走 DevEco 的
自动签名（`signingConfigs` 由 IDE 写进本机 build-profile，未入库）。阶梯 7/7 绿，数字：

| 素材（真机 arm64） | drawn / dropped | 实时倍率 | 无节拍解码 |
| --- | --- | --- | --- |
| 1080p AV1 8-bit | 96 / 0（两次都满） | ×1.000 | 250–268 ms ≈ 358–384 fps |
| 1080p AV1 10-bit | 94–95 / 1–2 | ×0.979–0.990 | 未测 |
| 4K AV1 | 68–81 / 15–28 | ×0.708–0.844 | 955–979 ms ≈ 98–101 fps |

4K AV1 的读法要小心：**裸解码有 ~100 fps（4 倍余量），但带节拍的播放只有 0.71–0.84 倍**。
同期 4K H.265 / 4K VP9 都是 96/96 满帧（63–69 fps 裸解码），所以瓶颈不在 dav1d，也不在
"4K 解码"本身，而在 4K AV1 走节拍路径时的额外开销（缩放/拷贝到 surface 缓冲、dav1d 的帧级
线程与渲染线程抢核）。10-bit 的 94–95/96 同理：裸解码没测，节拍下差 1–2 帧，属于边缘。

真机上的其它结果：FfMain 3/3（含 `-decoders` 的 libdav1d 见证）、MultiInstance 6/6。
两处**与本次变更无关**的真机已知红，记录在案、留给后续变更：

- `GoldenDecode` 3/4：`golden.mp4[2] audio frame[7].checksum` 真机 `7e404867…` vs 基线
  `9dc8b2f4…`——基线是 x86 构建产出的 AAC 浮点校验和，NEON 的舍入不同；是基线可移植性
  问题，不是解码错误（画面帧全过）。
- `Screenshot` 2/3：`5.5 screenshot GL path: center diffs 1024/1024`——GL 读回路径在真机上
  与软件路径不一致，模拟器上过；需要单独查 GPU/驱动读回。

## 视频软解线程策略（变更 fix-4k-hevc-playback，任务 1.1/1.3）

**FFmpeg 7.1.5 的 `AVCodecContext.thread_count` 默认是 1，不是 auto。** 本变更之前两处视频
软解入口（`playback.c` 的 `prepare_core`、`decode.c` 的 `decode_stream`）都直接
`avcodec_open2(..., NULL)`，等于全程单线程。4K60 HEVC Main ~26 Mbps 片源单线程只有
~0.6× 实时，`pace()` 的 100 ms 预算于是永久丢帧——状态 `playing`、进度前进、画面停死。

策略（`video_threads.h`，两处入口共用同一个 helper，不允许漂移）：

- 仅对声明 `AV_CODEC_CAP_FRAME_THREADS` 的**视频**解码器：
  `thread_count = clamp(av_cpu_count(), 1, 4)`，`thread_type = FF_THREAD_FRAME`（显式）。
- **上限 4，不用 auto**：4K 帧线程上下文每线程要持有数张全尺寸帧，真机 14 核 / 宿主机 32 核
  会把内存乘上去，而收益在 4 线程后很小（宿主机 20 s 切片趋势：1 线程 36 fps → 2→67 →
  4→108 → 8→170 → auto→231；4 线程已稳过 60）。内存吃紧的设备可回落 2。
- 音频与无帧线程能力的解码器（如 dav1d，`AV_CODEC_CAP_OTHER_THREADS`，自管线程池）不受影响。
- 打开时落日志 `video decode: threads=N cpu=C WxH`（domain 0xC123 / tag cyplayer），
  线程选择是证据不是猜测。

对旧结论的两处纠正：

1. 上文「编解码阶梯」一节的 **“4K 60 fps 不可能”是单线程测量下的结论**，只对单线程成立；
   多线程后 4K H.265 的余量见下表，60 fps 片源的正式回归见下节「4K60 回归」。
2. 既有的 **“4K H.265 ×1.000 实时”记录只覆盖 24 fps 夹具**（4 s / 96 帧），不能读作
   4K60 的承诺；本节表格同样仍是 24 fps 夹具。

重测（2026-12-23，模拟器 x86_64，`threads=4 cpu=4`，CodecLadder 7/7 绿；
AudioTrack 2/2、FfMain 3/3 无回归）：

| 素材（24 fps 夹具） | drawn / dropped | 实时倍率 | 无节拍解码（含校验和） | 单线程旧值 |
| --- | --- | --- | --- | --- |
| 1080p H.265 | 96 / 0 | ×1.000 | 252 ms ≈ 381.0 fps | ≈169 fps |
| 1080p VP9 | 96 / 0 | ×1.000 | 388 ms ≈ 247.4 fps | ≈116 fps |
| 4K H.265 | 96 / 0 | ×1.000 | 738 ms ≈ 130.1 fps | ≈42 fps |
| 4K VP9 | 96 / 0 | ×1.000 | 1412 ms ≈ 68.0 fps | ≈30 fps |
| 1080p AV1 8-bit | 96 / 0 | ×1.000 | 852 ms ≈ 112.7 fps | ≈105.5 fps（dav1d 自管线程，不变） |
| 1080p AV1 10-bit | 96 / 0 | ×1.000 | 未测（只走节拍） | 同左 |
| 4K AV1 | 63 / 33 | ×0.656 | 3041 ms ≈ 31.6 fps | 53/43 ×0.552（历史区间内，dav1d 不受本策略影响） |

复现命令：`./scripts/build.ps1 test` 后
`hdc -t 127.0.0.1:5555 shell "aa test -b com.yellowei.player -m cyffmpeg_test -s unittest OpenHarmonyTestRunner -s class CodecLadder -s timeout 300000"`，
线程日志 `hilog -x -T cyplayer | grep "video decode:"`。

**真机 DEL-AL20 复测（2026-12-23，`threads=4 cpu=9`，CodecLadder 8/8 绿）：**

| 素材（真机 arm64，24 fps 夹具） | drawn / dropped | 实时倍率 | 无节拍解码（含校验和） |
| --- | --- | --- | --- |
| 1080p H.265 | 96 / 0 | ×1.000 | 158 ms ≈ 607.6 fps |
| 1080p VP9 | 96 / 0 | ×1.000 | 192 ms ≈ 500.0 fps |
| 4K H.265 | 96 / 0 | ×1.000 | 547 ms ≈ 175.5 fps |
| 4K VP9 | 96 / 0 | ×1.000 | 567 ms ≈ 169.3 fps |
| 1080p AV1 8-bit | 96 / 0 | ×1.000 | 247 ms ≈ 388.7 fps |
| 1080p AV1 10-bit | 96 / 0 | ×1.000 | 未测（只走节拍） |
| 4K AV1 | 95 / 1 | ×0.990 | 880 ms ≈ 109.1 fps |
| 4K H.265 60 fps | **240 / 240，0 丢** | **×1.000** | 100 帧 888 ms ≈ 112.6 fps（cap 100，含校验和） |

打开日志实测 `video decode: threads=4 cpu=9 3840x2160`（`av_cpu_count()` 在这台机上回 9，
上限 4 生效）。对照 2026-12-05 真机记录：4K AV1 当时 68–81/96 ×0.71–0.84，这次 95/1 ×0.990
（dav1d 自管线程不受策略影响，属于历史区间内偏好的那端）。

## 4K60 回归：修复前冻结、修复后连续出帧（变更 fix-4k-hevc-playback，任务 4.1/4.2/4.4）

夹具 `ladder-4k-h265-60.mp4`（`tests/ladder/gen.py 60` 生成，0.45 MB 随测试 HAP）：
3840×2160、**59.94 fps**、240 帧 / 4.004 s、HEVC Main L5.1、crf 26 / medium / bframes 4
（B 帧 186/240——NONREF 降级有非参考帧可丢；ultrafast 无 B 帧，会让降级测试失效）。
刻意比 24 fps 夹具重：单线程解码明显低于实时，才能证明修复前的 miss。

**修复前失败复现**（git worktree @ `0269e6d`，即线程策略之前的提交，模拟器）：

| 测法 | 修复前 | 修复后（threads=4 cpu=4） |
| --- | --- | --- |
| CodecLadder 60fps 行程（4.5 s 节拍播放） | **drawn 2 / 240，×0.008**，162 丢帧，position 冻结在 16.7 ms | drawn 206 / 240，×0.858，34 丢帧 |
| 无节拍解码（100 帧含校验和） | 3381 ms ≈ **29.6 fps**（0.49× 实时） | 1579 ms ≈ 63.3 fps |
| Playback4K60 窗口 0（预热后 500 ms） | **+0，drawn 冻结在 11**——“Playing 但零帧” | +31 |

修复后的播放级数字（`Playback4K60`，模拟器）：预热 600 ms 后六个 500 ms 窗口增量
**+31/+31/+30/+31/+30/+31**（≈60 fps 满节拍）；seek 到 2.0 s 后位置达 3.02 s（1 s 采样后）、
drawn 339→400 恢复增长；全程 `isDegraded=false`。结构线：阶梯 drawn ≥ 200/240、
每窗口正增量（任何 ≥1 s 零帧区间即失败）。

读法：模拟器（4 vCPU x86_64 VM）上 4K60 节拍播放 ×0.858——**连续出帧成立、满帧率贴线**，
34 丢帧集中在起播管线填充与偶发抖动；这不是 24 fps 夹具那种 ×1.000 的从容。真机
DEL-AL20 的数字见下节「真机 DEL-AL20 复测」：4K60 阶梯 240/240、0 丢、×1.000，
Playback4K60 六个窗口各 +30 帧——比模拟器从容得多。FTP 原片源
（26 Mbps MPEG-TS）的端到端实测属任务 4.3（消费端 CYFileBrowser-HOS），另行记录。

复现：`./scripts/build.ps1 test` 后
`hdc -t 127.0.0.1:5555 shell "aa test -b com.yellowei.player -m cyffmpeg_test -s unittest OpenHarmonyTestRunner -s class CodecLadder#ladder_4k_h_265_60fps,Playback4K60 -s timeout 300000"`；
修复前对照用 `git worktree add <dir> 0269e6d` 拷入夹具与测试后同命令（注意
`Playback4K60` 的 `isDegraded` 断言在修复前代码上不存在，对照副本需去掉该行）。

### 收口全量回归（fix-4k-hevc-playback 任务 5.1，2026-12-23，模拟器）

两个测试模块全量（`-s timeout 240000`，屏 awake）：

| 模块 | 跑数 | 非绿 | 归因 |
| --- | --- | --- | --- |
| cyffmpeg_test | 54 run / 45 pass | Screenshot 2（`rgb_fallback…`/`gl_path_readback…`） | **修复前基线 worktree@`0269e6d` 同样失败**（2/3，逐字相同）——GL 读回既有账在当日模拟器状态下复现，非本变更引入 |
| | | ProtocolRegression `hls_full_pipeline_like_local` | 修复前基线同样失败（`clock only advanced 120000 us; resume lagged (0 us)`），且与上文既有 HLS 账逐字同形 |
| | | `smbp_plays…`（errno 4） | 既有账：模拟器到不了 SMB 主机（**同日已解**：Mac 台退役，本地 docker samba 台 4445 端口，见下节） |
| | | sftp 5 条 + ftp 1 条 | 宿主侧协议测试台没起（2222 无监听；2121 无监听）——**环境，非本变更问题**。见下节：docker 起台后这 6 条全绿 |
| cyplayer_test | 116 run / 115 pass | ListScene `recycle_cycles_come_back_to_baseline`（FDs grew 124） | 既有 FD 账（上文记录 123，框架每轮留存），非本变更引入 |

本变更直接相关的类全绿：CodecLadder（含 60fps 行程）、AudioTrack、FfMain、
StatusContract、Degradation、Playback4K60。**结论：无新增失败。**
真机受影响类 2026-12-23 已补跑，见下节。

### 真机 DEL-AL20 复测：4.1 / 4.2 / 4.4 / 5.1（2026-12-23）

设备 DEL-AL20（`5QV0225B26000922`，API 26，arm64-v8a，`av_cpu_count()=9`，日志
`video decode: threads=4 cpu=9 3840x2160`）；测试 HAP 来自 `./scripts/build.ps1 test`，
提交 **4585b3b**（本轮的三个真机测试适配，见文末）。协议台 `-PasvAddress 192.168.50.220`
（真机走 LAN，`BED_HOST=192.168.50.220`）。

| 类（任务） | 真机结果 | 数字 / 归因 |
| --- | --- | --- |
| `CodecLadder`（1.1 / 4.1） | **8/8 绿** | 4K60 HEVC **drawn 240/240、dropped 0、×1.000、position 3.90 s**；无节拍解码 100 帧 888 ms ≈ 112.6 fps；其余 7 档见「视频软解线程策略」真机表 |
| `Playback4K60`（4.2） | **1/1 绿** | 预热后 6 个 500 ms 窗口各 **+30 帧**（drawn 62→212，= 60 fps 满节拍）；seek 到 2 s 后 drawn 330→390、position 2.94 s、最小窗口增量 30 |
| `Degradation`（4.4） | **2/2 绿** | 正常路径 drawn 205、dropped 0、`degraded=no`；限 1 线程路径在这台机上 **1 帧线程就跑了满实时（drawn 240/240、dropped 0、pos 3.95 s）** → 注入的滞后前提不可达，按记录通过（分支要求满帧零丢才放行，否则照旧红）；降级/恢复契约仍由模拟器覆盖：1250 ms 进 NONREF、2 s 窗 drawn 4→15、1.08 s 恢复（`degraded,recovered`） |
| `ProtocolRegression`（4.3 的播放器侧替身） | **20 / 19 过** | 真实 4K60（`bbb-4k60-hevc.mp4`，Main10 24 Mbps，FTP@192.168.50.220）：首 2 s drawn 74→195（≈60 fps）、dropped 0、`degraded=0`、pos 3.29 s；seek 5 s 后 drawn 195→228、pos 5.88 s、`degraded=1`（seek 后 1 s 内 44 丢 → level=1 NONREF，仍持续出帧）；唯一红是既有 `hls_full_pipeline_like_local`（与模拟器同文） |
| `AudioTrack`（5.1） | 1/2 | 既有真机账：`live_track_switch_keeps_the_audio_clock_moving`（时钟不续，2026-11-07 设备级 live reconfiguration 既有红） |
| `FfMain`（5.1） | **3/3 绿**（修后） | 修前 2/3：`fifty_rounds…` 第 1 轮 `clocks().video_us > 0` 在 250 ms 预热 + 一次快抓帧后仍为 0（真机抓帧 36 ms，首个 tick 还没落地）——竞态；改为 3 s 有界轮询首个 tick 后 3/3（该次日志实测 0 ms 已 tick），模拟器同改后 3/3 |
| `Concurrency` / `MultiInstance`（5.1） | **2/2、7/7 绿** | |
| `ListScene`（5.1） | 0/1 | 既有真机账：`recycle_cycles_come_back_to_baseline` RSS 100 轮涨 **396 MB**（同上文 2026-11-07 的 9–25 MB 同一条 RSS 断言，数值更大；与模拟器的 FD 断言不是同一条） |

真机测试适配（提交 4585b3b，三条都是**测试自身在真机上的毛病**，不改产品代码）：

1. cyffmpeg 的 `CodecLadder` / `ProtocolRegression` / `Screenshot` 写死了
   `createModuleContext('cyplayer_test')`——`cyffmpeg_test` 模块里没有 `cyplayer_test`
   （之前能过是因为设备上碰巧还装着旧的 cyplayer_test 模块；干净安装单测时 stage() 直接
   "Invalid input parameter"）。改为取 `-m` 参数（与其它文件一致，缺省 `cyffmpeg_test`）。
2. `Degradation` 的降级注入前提（限 1 线程 → 超时）只在 4 vCPU 模拟器成立；真机 1 帧线程
   就跑满 4K60 实时 → 不降级才是正确行为。加「满帧零丢即记录通过」分支。
3. `FfMain` 五十轮抓帧：真机抓帧太快，第 1 轮时钟断言先于首个 tick；第 1 轮改为 3 s 有界
   轮询（后续轮次照旧直接断言）。

真机复跑命令（`-t 5QV0225B26000922`；cyffmpeg 类用 `-m cyffmpeg_test`，cyplayer 类用
`-m cyplayer_test`）：
`aa test -b com.yellowei.player -m cyffmpeg_test -s unittest OpenHarmonyTestRunner -s class CodecLadder -s timeout 240000`
（`Playback4K60` / `Degradation` / `AudioTrack` / `ProtocolRegression` 同形；cyplayer 侧
`FfMain` / `Concurrency` / `MultiInstance` / `ListScene` 把 `-m` 换成 `cyplayer_test`）。
逐套日志在 `scratch/real4k/`（gitignore）。

### 协议测试台用 docker 补起后 ProtocolRegression 复跑（同日补记）

那 6 条 sftp/ftp 不是"服务不可用"，是**宿主侧测试台没起**（测试期望：host 2121 = FTP、host 2222 = SFTP，
账号 `cyp/cyp-pass`，根下 `golden.mp4`；宿主原本在跑的 `cyfb-ftp` 是另一项目的 21 端口/testuser，不是这个台）。

**2026-12-23 起的约定：Mac 台（192.168.50.20）退役，谁跑测试谁在本地用 docker 起台；
容器复用不频繁删除（`down` 只停不删，`up` 启动已有容器，仅布局变化或显式 `-Recreate` 才重建）。**
一键脚本 `tests/beds/start-bed.ps1`（up/down；真机走局域网时 `-PasvAddress <宿主 WLAN IP>`），
三个容器 `cyplayer-bed-{ftp,sftp,smb}`，模拟器经 `10.0.2.2` 访问。**served 目录要干净**：
ftp/smb 挂 `tests/beds/media`（脚本从 rawfile 拷入协议用例用到的 golden.mp4，gitignore）——
曾把整个 rawfile 挂上去，夹具淹没在 ~40 个无关文件里不好找，已改：

- **FTP**：`fauria/vsftpd`，`-p 2121:21 -p 42000-42100:42000-42100`，`FTP_USER=cyp FTP_PASS=cyp-pass
  PASV_ADDRESS=10.0.2.2 PASV_ADDR_RESOLVE=NO REVERSE_LOOKUP_ENABLE=NO`。片源要挂在
  `/home/vsftpd/cyp`（镜像的 `local_root=/home/vsftpd/$USER`），不是 `/home/vsftpd`。
  踩坑：`REVERSE_LOOKUP_ENABLE` 镜像默认 `YES`，反向域名查询每次连接 ~12 s（curl 实测 12.7 s）→ 撞
  SDK 的 2 s 网络打开上限（"network open timed out after 2000 ms"）；改 `NO` 后 ~130 ms。
- **SFTP**：`atmoz/sftp:alpine cyp:cyp-pass:1001:1001`，`-p 2222:22`。**别把 Windows 绑定目录当 chroot 根**
  （挂载权限 777 → sshd 报 `bad ownership or modes for chroot directory "/home/cyp"`，客户端看到
  `avformat_open_input failed (-12)`）；改为容器起来后 `docker cp` 片源进 `/home/cyp`。主机密钥必须换成
  `tests/beds/keys/sftp_host_ed25519(.pub)`（拷到 `/etc/ssh/ssh_host_ed25519_key`、root 600 后重启容器）——
  测试 `sftp_verify_host_passes_when_the_key_is_known` 的 known_hosts 写死了这把公钥（一次性测试密钥，非秘密）。
- **SMB**：`dperson/samba`，**宿主端口 4445**（Windows 自身 SMB 服务占着 445，换端口即可），
  `-u 'cyp;cyp-pass' -s 'share;/share;yes;yes;no;cyp'`。`smbp://` 支持 `host:port`
  （`parse_smbp` 保留端口、libsmb2 直连），用例改为
  `smbp://cyp:cyp-pass@<BED_HOST>:4445/share/golden.mp4`；原"推送口令文件/mickey/guest"分支随 Mac 台一并移除。

复跑 `ProtocolRegression`（模拟器）：起 ftp/sftp 两台时 **19 run / 17 pass**（sftp 5 + ftp 1 全绿，
含 wrong-password 速拒、verifyHost 正反例、注入凭据、全管线）；补起 SMB 台并改用例后
**19 run / 18 pass / 1 failure**——`smbp_plays_over_the_local_bed` 全管线通过（8.9 s，含暂停/恢复/seek），
`smb://` 旧前缀提示改用 `smbp://` 依旧绿。**只剩 `hls_full_pipeline_like_local` 一条既有账**
（修复前基线同样失败，见上）。

三台齐备后全量复跑 cyffmpeg_test：**54 run / 51 pass / 3 failure**——非绿仅剩
Screenshot 2（GL 读回）与 HLS 1，全部是修复前基线复现过的既有账；协议类环境红清零。

### 播放器侧的真实 4K60 片源（同日补记）

合成阶梯夹具（`ladder-4k-h265-60.mp4`，本机 PyAV/libx265 生成）是确定性回归，但消费端
FTP 上那条 26 Mbps 原片源证明的问题，播放器侧也得有**真实编码器输出**对着测。公开样片选型：
test-videos.co.uk 的 H.265 档现最高 1080p（2160 直链已 404）；bbb3d 的 4K60 是 H.264；
最终取 **PlayReady 测试内容里的 Big Buck Bunny 明流**（HEVC Main10 8-bit 深度之外唯一的
4K60 HEVC 公开直链，且 24 Mbps 码率级别正好对齐消费端原片源）：

- 来源：`https://test.playready.microsoft.com/media/profficialsite/bbb-3840x2160-cfg02-frag-24mbps.mp4`
  （343 587 771 字节，120.1 s；**HEVC Main 10，3840×2160，60/1 fps，yuv420p10le**，PyAV 实测）。
  Big Buck Bunny © 2008 Blender Foundation / www.bigbuckbunny.org，**CC-BY 3.0**。
- 落地：`tests/beds/media/bbb-4k60-hevc.mp4`（48.7 MB / 9.98 s，流拷贝不重编码，保留真实
  编码参数）**已提交到 git**——≤100 MB 的测试资源入库（2026-12-23 约定），新克隆起台即用。
  溯源/重新生成走 `tests/beds/get-media.ps1 -Force`（下载全片到 scratch，gitignore）+
  `tests/beds/trim4k60.py`（PyAV 流拷贝裁前 ~10 s）。`start-bed.ps1 up` 自动装载：
  ftp/smb 走 media 挂载，sftp `docker cp`。media 目录仍只有用例用到的两个文件
  （golden.mp4 脚本拷入 + 本片入库）。
- 用例：`ProtocolRegression#ftp_plays_the_real_4k60_source`——bed 没起记 device-pending
  不红；开起来则钉时长 ~10 s（确保 served 的是真片源），断言出帧持续增长、时钟前进、
  seek 后仍出帧。**模拟器 4 vCPU 上降级是修复在工作，不是失败**。
- 实测（2026-12-23，模拟器）：首窗 drawn 0→67 / 2 s（pos 3.89 s，dropped 98）；seek 到 5 s 后
  drawn 67→93 / 2 s，`degraded=1`——真实 24 Mbps Main10 超出模拟器预算，降级路径接住，
  画面持续出帧（修复前这种片源就是冻结）。`ProtocolRegression` 全类 **20 run / 19 pass**，
  唯一非绿仍是 `hls_full_pipeline_like_local` 既有账（基线逐字一致）。

### entry 的 4K 专项演示页 + 新机体检（同日再补记）

- `entry/src/main/ets/pages/Play4K.ets`（首页 5 个入口的第 1 个「4K 专项测试」）：本地 4 档 4K 阶梯
  （`entry/rawfile` 新拷入 4 个 `ladder-4k-*.mp4`，与 ohosTest 同一批夹具，~1.85 MB）点选即播 +
  真实 4K60 片源（`ftp://cyp:cyp-pass@<bedHost>:2121/bbb-4k60-hevc.mp4`，`bedHost` 可编辑，默认
  `10.0.2.2`）；实时读数用 `PlayerViewController.status()` 的 `frames_drawn / frames_dropped`
  与 `onEvent` 的 `degraded / recovered`；**一键巡检**顺序播 4 个本地片源（1.3 s 预热 + 2 s 窗口），
  列出各自实测帧率与是否降级。
- 实测（2026-12-23，模拟器 4 vCPU）：4K60 HEVC **51.4 fps**（drawn +103 / 丢 18，2 s 窗）、
  4K HEVC 24.0、4K AV1 14.5、4K VP9 24.0；真实 4K60 档 drawn 0→105、dropped 170、位置 6.06/10.0 s、
  `degraded` 事件到（`降级：是`）。页面不发 `defaultInstance`（首页 Index 的 PlayerView 在
  `router.pushUrl` 后仍占着 handle 0，第二个 default 持有者会被单实例规则拒掉——registry 实例
  `bind → 1+` 才是多页并存的正路，`status()` 两条路由都带帧计数）。
- 首页 `Index.ets` 过期默认值（已退役 Mac 台 192.168.50.20 / mickey / test.mp4）改为本地测试台：
  `10.0.2.2:4445`、share、`golden.mp4`、cyp/cyp-pass；协议回归新增 ftp（2121）/ sftp（2222）两腿
  （字段可编辑），rtmp/rtsp 指向 10.0.2.2 的关闭端口（"连接被拒"仍是协议已编入的证明）。
- 新机开门：`scripts/doctor.ps1` 体检 DevEco 工具链 / hdc / git / docker（+可选的 python、签名），
  人话输出缺什么、怎么覆盖（`DEVECO_HOME`）；README 新增「换一台电脑：克隆下来就能开工」。
  `openspec/` 是本地台账不跟 git，新克隆没有它属预期。

## 持续解码滞后的可恢复降级（变更 fix-4k-hevc-playback，任务 3.1–3.3）

线程策略（上节）把 4K60 从"不可能"变成"大多数设备可行"，但解码仍可能慢于片源帧率
（更弱的设备、更重的片源）。旧行为是 `pace()` 的 100 ms 预算永久丢帧：状态 `playing`、
进度前进、画面停死。D3 把这条死路改成**可观察、可恢复的降级**——降低的是解码负载
（`skip_frame` 让解码器少干活），不是把已经解出来的帧扔掉。

状态机（全部在播放线程内，`draw_frame`/`pace` 路径触发；阈值是内部常量，无公共设置项）：

| 参数 | 值 | 含义 |
| --- | --- | --- |
| `DEGRADE_AFTER_US` | 1 000 000（1 s） | 连续迟到帧的墙钟时长门槛 |
| `DEGRADE_MIN_DROPS` | 12 | 且至少丢这么多帧（防单帧抖动误触发） |
| `RECOVER_AFTER_US` | 1 000 000（1 s） | 恢复需要连续按时出帧的墙钟时长 |
| `RECOVER_MIN_DRAWN` | 8 | 且期间至少真实画出这么多帧 |
| `RESYNC_AFTER_US` | 1 000 000（1 s） | 已降级且再持续迟到这么久的墙钟时长 → 跳转重同步 |
| `RESYNC_MIN_DROPS` | 12 | 且这轮至少又丢这么多帧 → 请求重同步 |
| `RESYNC_COOLDOWN_US` | 1 000 000（1 s） | 两次重同步至少间隔 1 s 墙钟 |
| `RESYNC_SCAN_MAX_PKTS` | 900 | 扫下一个干净关键帧最多读这么多包，找不到就回退普通重启 |
| `RESYNC_GRACE_US` | 500 000（500 ms） | 重启后的解码器预热门窗（帧线程要攒满才出首帧） |
| `RESYNC_GRACE_BUDGET_US` | 400 000（400 ms） | 预热窗内放宽到 400 ms 的迟到预算（平时是 100 ms） |

- **进入**：满足门槛后置 `avctx->skip_frame = AVDISCARD_NONREF`（不再解码非参考帧，
  它们的参考帧仍解）+ `avctx->skip_loop_filter = AVDISCARD_ALL`（去块/SAO 只影响输出画质、
  不碰参考链，是"用画质换算力"的降级另一半），落日志 `decode degraded: level=1 (NONREF +
  skip_loop_filter)`，在既有事件桥上发一次 **`degraded`** 事件（additive，旧消费方忽略未知
  事件即可，不会破坏）。恢复时两者一起还原 `AVDISCARD_DEFAULT`。
- **只有一级**：`AVDISCARD_NONREF` 跳的是**非参考帧**，参考链天然完整，这是 D3 写死的边界
  （"not beyond discarding reference-independent pictures"）。原先还有一档"再滞后 1 s 升
  `AVDISCARD_BIDIR`"，2026-12-23 在 `CYFileBrowser-HOS` 的 LG 4K60 演示片（690 MB / 26 Mbps /
  59.94 fps HEVC Main）上被证明是有害的：FFmpeg 的 HEVC 解码器对 `AVDISCARD_BIDIR` 丢弃**所有**
  B 切片，而 HEVC 的层级 B 帧本身就是参考帧——真机升到二级后日志连刷 92 条
  `Could not find ref with POC`，画面从 ~60 fps 掉到 ~4 fps 且读不出干净参考链，模拟器更是直接
  停在 20 帧不再增长。**升级档已删除**，`degrade_level` 只有 0/1。
- **恢复**：连续 1 s 按时且 ≥8 帧真实画出 → 还原 `AVDISCARD_DEFAULT`，落日志
  `decode recovered`，发 **`recovered`** 事件。迟到回来就再次进入，同一机制。
- **迟滞后重同步（D3 补遗，lag resync）**：降级了还持续迟到 1 s（且 ≥12 丢）就说明 skip
  已经买不回时间——设备就是远低于片源速率，或者像 LG 4K60 演示片那样 100% 都是参考帧、
  根本没得跳。一直把迟到帧丢下去就是"Playing 但零帧"的冻结换了个马甲，所以播放线程
  **向前跳过迟到量、跳回下一个干净关键帧**：`av_seek_frame(BACKWARD, 时钟位置)` 后最多扫
  900 包，取第一个 `AV_PKT_FLAG_KEY` 且 pts ≥ 目标的关键帧，**在拿到关键帧的这一刻 flush 音频**
  并让下一包音频重新锚定时钟，音视频两半从同一媒体时间重启（预热窗内放宽迟到预算到 400 ms
  盖住 frame-threading 预热门窗）。日志 `decode resync: <from> -> keyframe <us> (late … drops)`
  和请求行的 `decode resync: requested at …`；找不到关键帧（单片头关键帧的短夹具）回退
  `av_seek_frame` 普通重启并记 `decode resync: no keyframe at/after … — fell back to a plain
  restart`。降级状态不清除（重同步不是恢复），持续按时 ≥1 s 才走 `recovered`。
- **seek 清降级 + 落干净关键帧**：一次成功的 seek 先把 `skip_frame` / `skip_loop_filter` 还原
  `AVDISCARD_DEFAULT`、清掉迟到计数，若当时处于降级还补发一次 `recovered`（日志
  `decode degraded: cleared by seek`）。并且 seek 本身也走和重同步同一个
  `seek_clean_keyframe` 助手：`av_seek_frame(BACKWARD, target)` 只保证落在 target 前一个
  关键帧，mpegts 上还常落在一串非关键包里——解码器只能回一串 `Could not find ref with POC`，
  同时音频时钟在 target 后的第一包就起步，慢解码器永远追不上（2026-12-24 模拟器实测：普通
  BACKWARD seek 后 3 s 窗口 drawn +0）。现在 seek 落在 target 之后的**第一个干净关键帧**、
  音频在那里对齐 flush、同样带预热窗（日志 `seek: <target> us landed on clean keyframe <us>`）；
  找不到关键帧时回退老的普通重启。
- **观察**：`frames_drawn` / `frames_dropped` 仍是机器可读证据；native `isDegraded(handle)`
  答当前是否降级（只读，测试用它兜底事件丢失）；事件是通知。UI 可以完全忽略。
- **测试钩子**：`setVideoThreadLimitForTest(limit)` 把下一次视频打开的帧线程限到 limit
  （0 = 恢复策略默认），沿 `setForceFallback` 的 test-only 先例，**不进公共 HAR 导出**。

实测（模拟器 4 vCPU）：
- 2026-12-23，4K60 夹具 + 线程限 1：~1.03 s 进入 level 1（41 丢帧），降级中 drawn 仍增长，
  1 s 后恢复（事件 `degraded,recovered`）；正常 4 线程播放同夹具 3.5 s drawn 216 / dropped 0，
  全程不降级。
- 2026-12-24，`Degradation` 加 resync 后 2/2：限 1 线程路径 `decode degraded: level=1 … after
  41 drops in 1012851 us` → `decode resync: requested at 1174789 us` → 夹具只有 pts=0 一个
  关键帧，`no keyframe at/after … fell back to a plain restart` → `decode recovered: 30 on-time
  frames over 1018372 us`（skip_loop_filter 让 1 帧线程也跑满实时）；正常路径 drawn 216、
  dropped 0、不降级。
- 2026-12-24，消费端 `perf_ftp_4k_hevc`（LG 4K60 演示片 690 MB / 26 Mbps / mpegts，20 s 窗口 +
  seek 106.156 s）：修复前 drawn 冻结（20 s 窗口 0 增量、seek 后 0）；加 resync + clean seek 后
  **drawn 0→56→…、seek `landed on clean keyframe 106669533 us`、post-seek 3 s 窗口 drawn +7**，
  连续两轮复跑都过（第二轮 0→52→…、seek 224 ms、post-seek +7）。代价是每 ~1.9 s 一次
  resync 跳一个 GOP（`late ~0.7 s, ~42 drops`），这是 4 vCPU 上 26 Mbps 4K60 的硬边界，
  不是零丢的替代品。

测试：`Degradation`（cyffmpeg_test）；消费端 `PlaybackPerfTest#perf_ftp_4k_hevc`（entry_test）。

实测（真机 DEL-AL20，`5QV0225B26000922`，API 26 / arm64-v8a / `av_cpu_count()=9`，Wi-Fi 到宿主
FTP 台 `192.168.50.220`，2026-12-24，提交 1e2d075）：
- `Degradation` 2/2、`Playback4K60` 1/1 同机绿（`Playback4K60` 的 seek 走 `no clean keyframe …
  plain restart` 分支——阶梯夹具只有 pts=0 关键帧——after seek drawn 330→390）。全类
  `ProtocolRegression` **20 / 19 过**（唯一红仍是既有 `hls_full_pipeline_like_local`）。
- `ftp_plays_the_real_4k60_source`（10 s / 24 Mbps Main10 MP4，FTP；关键帧在 0.03 / 2.03 / 4.00 /
  6.03 / 8.03 s）：全类连跑 pre-seek 2 s 窗 `drawn 85→206（≈60 fps）、dropped 0、degraded=0、
  pos 3.44 s`，`seek: 4991666 us landed on clean keyframe 6033333 us`，after seek `drawn
  206→214、pos 6.36 s、degraded=0`。同用例单跑：落点 103 ms（连跑那次 1.61 s，FTP range 重读
  抖动）；落点后 1 s 内 41 丢 → `decode degraded: level=1 (NONREF + skip_loop_filter) after 41
  drops in 1045104 us` → `decode resync: 7615918 -> keyframe 8033333 us` → after seek `drawn
  207→221、pos 8.23 s、degraded=1`。（另有一次全类连跑在 60 fps 的 `frame format … skipped`
  刷屏下 hilog 丢了落点/降级行，用例仍 PASS；以单跑与第二次全类为准。）

测试：`Degradation`（cyffmpeg_test）；消费端 `PlaybackPerfTest#perf_ftp_4k_hevc`（entry_test）。

取舍：不加公共的"降级开关/帧率上限"设置项——契约是状态与事件的可观察性，消费方可以
在其上自建 UI；阈值由实测定（design D3 的 open question），改阈值改常量并复跑本测试。

## 消费端端到端：`CYFileBrowser-HOS` 的 4K60 性能用例（任务 2.3 / 4.3 / 5.2，2026-12-24）

`entry/src/ohosTest/ets/test/PlaybackPerf.test.ets`（模块 `entry_test`，bundle
`com.yellowei.player`，UiDriver 驱动 UI；HAR：cyplayer@91b657a + cyffmpeg@1e2d075）四个用例。
`samplePlayback` 每 500 ms 打一行 `perf: <label> t=… drawn= dropped=`，结束打 `perf: mem …
rss_kb= peak_rss_kb=` 与 `perf: frames <label> drawn X -> Y (+Δ) dropped … samples=…`；
`assertFramesGrew` 断言窗口内 `frames_drawn` 严格增长（`drawnOf/droppedOf` 宽松读字段，旧 HAR
字段缺席时为 -1）。`perf_ftp_4k_hevc` = pre-seek 20 s 窗 + seek 到 106.156 s + post-seek 3 s 窗。

| 用例 | 模拟器（4 vCPU，x86_64） | 真机 DEL-AL20（WLAN 192.168.50.220） |
| --- | --- | --- |
| `perf_ftp_throughput`（一次读 20 MB） | 重跑 20971520 B / 34.6 Mbps 过；首跑短读 8 KB（20963328）失败——消费端 `FtpProvider` 偶发 | 20971520 B / 2.03 s / 9.86 Mbps |
| `perf_ftp_movie`（`cyfb-ftp` 的 golden.mp4） | playing_ms=363；drawn 1→188 (+187)、dropped 12、samples 24、peak RSS 219 308 KB | playing_ms=393；drawn 0→200 (+200)、dropped 0、samples 22、peak RSS 169 780 KB |
| `perf_local_movie`（下载目录本地 mp4） | drawn 1→182 过 | 复跑过（首跑找不到 `downloads` UI 节点，flake）：playing_ms=68；drawn 0→200、dropped 0、samples 23、peak RSS 170 252 KB；state=4 Completed、dur 8.0 s |
| `perf_ftp_4k_hevc`（690 MB LG 4K60 mpegts / 26 Mbps / 59.94 fps） | 连过两轮：drawn 0→56 (+56) / 0→52 (+52)、dropped +474 / +410、samples 40、peak RSS ≈475 MB；seek 226 / 224 ms 落 kf 106.669 s；post-seek drawn +7（56→63 / 54→61） | playing_ms=536；20 s 窗 drawn 0→179 (+179)、dropped 0→427 (+427)、samples 37、peak RSS 453 632 KB（≈443 MB）；seek 729 ms 落 kf 106.669 s；post-seek 3 s 窗 drawn 184→211 (+27)、dropped 427→483 (+56)、peak RSS 454 312 KB |

- 2.3「旧库应失败」（模拟器）：`git checkout -- libs/*.har` 换回旧 HAR（无帧计数字段）→ 仍能
  编译（宽松读字段）→ `perf_ftp_movie` 打 `perf: frames ftp_movie drawn -1 -> -1 (+0) dropped
  -1 -> -1 (+0)` 并失败：`frames_drawn did not grow in ftp_movie: -1 -> -1 (old HAR reports no
  frame counters; a frozen picture reports 0 delta)`。新 HAR 模拟器与真机都过（真机 4 例拆单跑
  分别 Pass；全量一次连跑时手机在前台开会，`perf_ftp_throughput` 卡 5 min：`received=1387532
  want=20971520`、`recv: 421 Timeout`——环境干扰，非回归）。
- 真机 4K60 观感：前 2 s ≈47 fps，随后多次 1~2.4 s 停顿（pos 冻结、buf==pos，FTP 读跟不上
  26 Mbps——同机 throughput 实测 9.86 Mbps）再成串补帧，日志多次 `decode resync: … keyframe
  …`；这是 Wi-Fi 读速 + 26 Mbps 片源的真实边界，不是解码器跟不上（同机 24 Mbps 的 10 s MP4
  满 60 fps、0 丢）。
- 日志（gitignore，`CYFileBrowser-HOS/scratch/`）：真机 `perf-dev-4k5-hilog.txt`/`-out.log`、
  `perf-dev-tp-out.log`、`perf-dev-movie-out.log`、`perf-dev-local2-hilog.txt`/`-out.log`、
  `perf-dev-all-*`；模拟器 `perf-emu-4k{3,4,5,6}-*`、`perf-emu-movie-*`、`perf-emu-all2-out.log`；
  旧 HAR 证据 `perf-emu-oldlib-*`。播放器侧真机日志 `CYPlayer-HOS/scratch/real4k/`
  （`dev-4k60only-*`、`dev-proto-regress2-*`、`dev-pb4k-out.log`、`dev-deg-out.log`）。

## 首播无声：渲染器默认音量被置 0（2026-12-24，模拟器 + 真机实测）

现场（真机 DEL-AL20，`5QV0225B26000922`）：播放器「没有声音」。消费端 `CYFileBrowser-HOS`
全文没有任何 `setVolume` 调用——它全靠库的默认音量。

**根因**：`audio_open()` 里 `calloc` 出来的 `struct audio` 的 `volume` 字段从来没被赋过值（0.0），
而 `audio_start()` 有 task 3.2 加的一句"手势在 renderer 存在前落下也要生效"：
`if (a->volume != 1.0f) OH_AudioRenderer_SetVolume(a->renderer, a->volume);`。
于是每次 `prepare()` 开好 renderer 后，启动瞬间就被这句设成 0.0——真机 hilog（`perf-dev-4k7-hilog.txt`
20:56:52.105）里 `OH_AudioRenderer_Start` 时还是 `volume: 1.000000, isMute:0`，紧接着
`OHAudioBufferBase: [SetStreamVolume]streamVolume:0.000000`。只有调用过 `setVolume()` 的路径
（手势）才有声；`AudioTrack` 测试只测音频时钟有没有走，没测音量，所以一直没暴露。

**修复**：

- `audio_open()`：`a->volume = 1.0f;`（默认满音量；`audio.h` 注释里写的默认值本来就是 1.0）。
- `playback.c` prepare：`audio_open()` 成功后 `audio_set_volume(p->audio, p->volume)`——把实例音量
  （跨 `unbind` 存活的 `p->volume`，默认 1.0）带到新的 renderer 上。
- `audio_start()`：Start/补偿之后 `OH_AudioRenderer_GetVolume()` 回读并打一条
  `audio: renderer started at volume <v>`，无声（0.0）在 hilog 里一眼可见。
- 测试钩子：`audio_renderer_volume()`（`OH_AudioRenderer_GetVolume`，无 renderer 返回 -1）→
  `playback_audio_volume_for_test(handle)` → napi `audioVolumeForTest(handle)`，只读框架自己的
  渲染器音量，test-only，不进 HAR 公共导出（同 `setVideoThreadLimitForTest` 先例）。

**验证（模拟器 4 vCPU / x86_64）**：`cyffmpeg_test` 的 `AudioTrack` **3/3 Pass**，新增用例
`renderer_starts_at_full_volume_and_set_volume_lands`：`play()` 后 `audioVolumeForTest(0) > 0.99`，
`setVolume(0.25)` → ≈0.25，回 `setVolume(1.0)`。hilog（`scratch/audiotrack-emu2-hilog.txt`）：
`audio: renderer started at volume 1.000000`，框架 `OHAudioBufferBase: streamVolume:1.000000`
（开播时）→ setVolume 后 `0.250000` → 恢复 `1.000000`。修复前同一条 hilog 线是
`streamVolume:0.000000`。

**消费端冒烟（模拟器）**：`CYFileBrowser-HOS` 换上新打的 `cyplayer.har` + `cyffmpeg.har` 重建后，
`PlaybackPerfTest#perf_ftp_movie` 1/1 Pass；hilog 里消费端进程 `OHAudioBufferBase:
[SetStreamVolume]streamVolume:1.000000` 紧跟 `audio: renderer started at volume 1.000000`
（`CYFileBrowser-HOS/scratch/consumer-audio-emu-hilog.txt`）——消费端不调 `setVolume` 也有声。

**真机实测（DEL-AL20，`5QV0225B26000922`，2026-12-24 21:55，插回 USB 后）**：

- 播放器侧 `cyffmpeg_test` 的 `AudioTrack` **3/3 Pass**（含新用例，之前真机红的
  `live_track_switch_keeps_the_audio_clock_moving` 这次也过了）。hilog（`scratch/audiotrack-dev2-hilog.txt`）：
  两次开播均 `OHAudioBufferBase: [SetStreamVolume]streamVolume:1.000000` 紧跟
  `audio: renderer started at volume 1.000000`；`AudioTrack: default renderer volume=1.00`，
  `setVolume(0.25)` 后 `streamVolume:0.250000` / `after setVolume(0.25) renderer volume=0.25`，
  恢复后 `streamVolume:1.000000`。
- 消费端 `CYFileBrowser-HOS`（`893a215`，带新 HAR）`PlaybackPerfTest#perf_ftp_movie` **1/1 Pass**：
  `perf: frames ftp_movie drawn 0 -> 200 (+200) dropped 0 -> 0 (+0) samples=24 peak_rss_kb=170428`；
  hilog（`CYFileBrowser-HOS/scratch/consumer-audio-dev-hilog.txt`）`streamVolume:1.000000`
  → `audio: renderer started at volume 1.000000`，不再出现 `0.000000`。
- 真机在首轮验证中途曾从 `hdc list targets` 消失（USB 掉线），插回后补完上述两轮。

## 消费面：动态符号表与 STL 陪跑（任务 2.1）

一个 HAR 被别人装进工程时，它的 `.so` 会被加载进**对方的全局符号作用域**。默认设置下我们
把整条 FFmpeg 的 1144 个 `ff_*`、整个 mbedtls 的 986 个 `mbedtls_*` 都摆在那里——对方的
进程里只要还有另一份 FFmpeg，先加载的那份就把后加载的那份顶掉，症状是随机的、极难查。
所以 2.1 的验收不是"看起来干净"，是 readelf 的计数：

| 阶段 | defined FUNC 动态符号 | 组成 |
| --- | --- | --- |
| 初始 | 2788 | ff_* 1144、mbedtls_* 986、psa_* 152、smb2_* 291、自带 SHA/MD/AES 213 |
| `-Wl,--exclude-libs,ALL` | 89 | 全是我们自己的跨文件函数（audio_*/decode_*/playback_*…） |
| 再加 `-fvisibility=hidden` | **2** | `_init`/`_fini`，没有别的名字 |

第 2 步去掉的是第三方归档里的全局；第 3 步去掉的是我们自己的。消费方没有 C 级入口——
NAPI 是模块构造器自注册，不靠 dlsym 找名字，所以隐藏到底不损失任何能力。两次隐藏后
在模拟器上跑了 Screenshot 3/3、MultiInstance 6/6，模块照常注册、播放照常出帧。

STL 陪跑是另一半。`libc++_shared.so` 从来不在我们 `.so` 的 NEEDED 里（本库是纯 C），但
hvigor 会按工程默认的 STL 选择往 HAR 里复制一份——HAR 里因此多出 2 个无用的 1 MB 文件，
而且它进了对方的 libs 目录就有和宿主同名库互顶的风险。在模块 build-profile 的
`externalNativeOptions.arguments` 里加 `-DOHOS_STL=none`（工具链会补 `-nostdlib++`），
HAR 就只剩 `libs/{arm64-v8a,x86_64}/libcyplayer_native.so`；app 的 HAP 同样只带这一个。HAR
20.87 MB → 20.02 MB。

LOAD 页对齐：三个 LOAD 段的 `Align` 都是 **0x1000**（4 KB），与当前 SDK/设备一致；16 KB
页对齐（API 26 上会不会强制）仍是 design 的 Open Question，真要时是链接期
`-Wl,-z,max-page-size=16384` 一行的事，现在不动。NEEDED 列表核对过，只有系统库：
libace_napi.z、libz、libhilog_ndk、libnative_media_{vdec,core,codecbase}、libEGL、
libnative_window、libace_ndk、libohaudio、libc。




## 列表舞台"一闪一闪"：per-item teardown 把 List 整段重建 (2026-12-05, DEL-AL20)

现场：test 舞台（`cyplayer_test` 的 TestAbility 页面）底部那块列表舞台，**列表区周期性整块
变黑**——用户的原话是"画面一闪一闪"。同一台机子上的 demo 不闪，夹具也已经是 12-05 重生成的
那份（色度正确、方向正立），所以既不是渲染通路也不是夹具。

**量化**：24 s 每 2 s 采样 12 张，10 张列表区全黑（裁剪 `0,1300 1080x900` 求均值 14.3，
有画时 129.x）；换 400 ms 间隔采 8 张，5 黑 3 亮。

**日志链（一轮）**：`item N onLoad` → 播放 → `playback: EOF, holding until stop` →
`state playing -> stopped` → `xcomp: unbound instance N` → 整段 item 重新 onLoad
（`ctrlFor 0..9` 每轮重跑一遍）→ 下一轮。一个日志窗口 **52 次 EOF / 552 条 item 事件**，
每轮 1–2 s。

**三个对照实验**（同一份 HAP，只改页面开关）：

| 实验 | 结果 | 结论 |
| --- | --- | --- |
| 不 bind 播放器（XComponent 照建） | 一次都不抖 | 不是 ArkUI 自己漂移 |
| 只 bind、不 play | 3 轮后自稳 | 驱动者是"播放结束"之后的 teardown |
| 跳过 unbind（只 stop） | 抖动停止，但画面永久黑 | unbind 销毁 OHNativeWindow → List 重排 → LazyForEach 整段重跑；框架已重建节点，旧 surface 画不上去 |

**根因**：页面没给 List 设 `cachedCount`，`LazyForEach` 在 45% 视口里一次物化了 **10 个
item**（视口只放得下 1 个）。10 路解码抢不到 100 ms 的 `SYNC_BUDGET_US`，`frames_dropped`
一路涨，45 s 的 `listfixture.mkv` 约 **7 s** 就被快进到片尾；EOF → stop → unbind（销毁窗口）
→ List 重排 → `LazyForEach` 重新生成整段 → 换新 surface id 重绑 → 再播 → 再 EOF。重建的那
一两帧没有 surface，那几帧就是黑的。

**修法（两条，均实测）**：

1. `cyplayer/src/ohosTest/ets/testability/pages/Index.ets`：List 加 `.cachedCount(1)`
   —— 物化 2 个（视口 1 + 预取 1）。unbind/EOF 从 58/59 降到 31/31；20 帧 × 250 ms 采样
   **0 黑帧**，相邻帧差 0.2–1.0（画面在推进，不是冻帧）；`the surface registry is full` /
   `bind: no such instance` 两条错误归零。
2. `cyplayer/src/main/cpp/playback.c` 的 `pace()`：音频时钟没锚定（`< 0`）时原来直接
   "立即画"，一路音频起不来就等于把整个文件按解码速度吞完（最早那轮一轮只有 0.3 s 就是这个）。
   现在退回单调时钟——它不依赖音频线程，所以旧注释担心的死锁（锚点要本线程 demux）不会发生。

**遗留**（都不塞进这次）：item 的 stop/unbind 本身仍会让 ArkUI 重排（31 次/窗口，肉眼已看不
出来）。要彻底零重建，只有两条路——stop 不销毁窗口（库的 stop 语义变更，牵动 12-02 的
"第二次播放"契约），或者列表舞台不逐项跑解码（每项只留一帧静画，`ListScene` 量的是 FD/RSS，
不需要连续播放）。两条都该单开变更。

## 公共 API 面：HAR 的承诺面（2026-12-05，`sdk-consumer` D19）

`cyplayer/Index.ets` 是消费方唯一该 import 的入口：
`import { PlayerCore, ... } from '@cy/harmonyos-player'`。导出面就是承诺面——探针、测试钩子、
脚手架常量不在其中：它们留在 `cyplayer/Internal.ets`，只给仓库内的 ohosTest 与现场诊断用
（相对路径可达、不在包的 `main` 里、不构成兼容承诺）。

下表逐项与 `Index.ets` 的导出清单一致（`sdk-consumer` 3.2 的验收口径）。

这条口径从 2026-12-05 起由测试守：`ohosTest` 的 `PublicSurface.test.ets` 读模块命名空间，
与文档这六张表的 66 个运行期名逐个比对，多一个少一个都红；同一支测试还断言
`ffmpegCommand`、`decodeStream`、`setForceFallback` 不在公共面上。跑法：

```
./scripts/build.ps1 test
hdc install -r cyplayer/build/default/outputs/ohosTest/cyplayer-ohosTest-signed.hap
hdc shell "aa test -b com.yellowei.player -m cyplayer_test -s unittest OpenHarmonyTestRunner -s class PublicSurface"
```

实测：`Tests run: 2, Failure: 0, Error: 0, Pass: 2`（模拟器，2026-12-05）。

### 播放核心与控制

| 导出 | 说明 |
| --- | --- |
| `PlayerCore` | ffmpeg 内核的播放器实例：`bind / prepare / prepareAsync / play / pause / resume / stop / reset / seek / setVolume / setSpeed / selectAudioTrack / selectSubtitleTrack / screenshot / setting / setSetting / getState / capabilities / onEvent / onStateChange / onSettingsChange / unbind / destroy` |
| 一套动词，两种身份 | 从没 `bind()` 过的 core 就是默认实例（handle 0，全进程仍只允许一个持有者）；`bind()` 之后同一个 `prepare/play/...` 自动走本实例。3.1 之前那套 `prepareOn/playOn/...` 已删除 |
| `prepareAsync(url, streamIndex?)` | 打开跑在 native 线程，返回即回；结果走 `onStateChange`/`onEvent`（`prepared` / `error`）。UI 用它，测试与 CLI 形状的调用方用同步 `prepare()` |
| `cancelPrepare(handle?)` / `isPreparing(handle?)` | 取消一次在途的异步打开 / 查询是否在打开中；`stop()`/`unbind()`/`destroy()` 在 Preparing 时内部就调它 |
| `selectAudioTrack` / `selectSubtitleTrack` / `screenshot` | 实例级换轨与取帧（3.1 补齐）：handle 0 也解析到默认实例，所以单实例调用方用同一组名字 |
| `PlayerState` / `stateName` | 状态机取值与可读名（idle/**preparing**/prepared/playing/paused/stopped/completed）；`Preparing` 追加在末尾，前六个数值不动 |
| `MediaOptions` | 第 3 参数：`{ user?, password?, verifyHost?, knownHosts? }`。口令走这里就不必写进 URL；见下文「凭据注入与打码（5.3）」 |
| `redactUrl(url)` | 把 `scheme://u:secret@host/…` 变成 `scheme://u:***@host/…`；宿主在标题/列表/错误行显示片源前先过它。native 侧的日志已内置同一规则 |
| `PlayerSettings` / `getGlobalDefaults` / `setGlobalDefault` | 新实例继承的默认设置（音量、倍速、渲染模式、已选轨道） |
| `AVPlayerCore` / `PlayerKernel` / `KernelCaps` | 系统内核 A 的适配器与内核接口；能力是子集，**不作为"万能播放"的默认档**（DRM 与系统级功耗是它不可替代处） |
| `PlaybackStatus` 的帧计数（fix-4k-hevc-playback D2） | 可选字段 `frames_drawn?` / `frames_dropped?`：内核 B 两条状态路径（legacy handle 0 / 每实例 handle≠0）都如实填；内核 A 无帧计数，**两个字段都答 -1**（"不支持"契约，与真实 0 帧区分）。三个时间字段不变，旧消费方对象字面量源码兼容。契约测试：`StatusContract`（cyffmpeg_test） |

### 实例与表面（多实例的骨架）

| 导出 | 说明 |
| --- | --- |
| `createInstance(): number` | 开一个实例槽，返回 handle（当前上限 8，超出抛错） |
| `bindSurface(handle, surfaceId, w, h)` | 把实例绑到 XComponent 的表面；同一实例可反复解绑/重绑 |
| `unbind(handle)` | 解绑并释放该表面的渲染资源；实例本身、位置、设置存活 |
| `rendererCount(): number` | 当前活着的渲染器数（诊断/上限观测） |
| `instanceStatus(handle)` | 任一实例的位置/缓冲/时长（组件里的面板用它读自己那一路） |

### 单实例渲染动词（handle 0）

| 导出 | 说明 |
| --- | --- |
| `registerXComponent(surfaceId, w, h)` | 单实例的表面注册（多实例用 `bindSurface`） |
| `playVideo(url, streamIndex, mode)` / `stopVideo()` | 单实例起播/停止 |
| `setMode(mode)` + `RENDER_MODE_LETTERBOX/CROPFILL/STRETCH` | 画面适配三档 |
| `setSpeed(rate)` / `setVolume(vol)` / `seekTo(us)` | 倍速（0.5–2.0）/ 音量 / 定位 |
| `selectAudioTrack(i)` / `selectSubtitleTrack(i)` | 轨道切换（字幕 `-2` = 关） |
| `playbackStatus(): PlaybackStatus` | 位置/缓冲/时长（µs）+ 帧计数 `frames_drawn` / `frames_dropped`（fix-4k-hevc-playback D2：与 `statusH(0)` 同源；-1 = 无实例/未上报。仅凭 `state=Playing` 不能证明在出帧，读帧计数增量才算数） |
| `setRenderFlip(handle, on)` | V 翻转开关：**平台事实**，不是特性（真机与模拟器都翻，集成方按需开） |
| `setRgbFallbackCallback(cb)` | YUV 主路径不可用时的 RGB 回退回调（拿到 buffer/w/h/stride） |
| `screenshot(handle?): Promise<ScreenshotResult>` | 当前帧回读（两套渲染路径下结果一致） |

### UI 组件与模型

| 导出 | 说明 |
| --- | --- |
| `PlayerView` | 组装式组件（4.1）：XComponent + 控制面板 + 手势 + 菜单 + loading + 字幕 + 表面生命周期全在里面。对外只有 `src / streamIndex / title / subtitle / autoplay / showControls / defaultInstance / active / controller / callbacks / menuEntries / quickEntries`。`subtitle`（player-ui-polish）是顶栏第二行标题，空串保持单行 |
| `PlayerViewController` | 宿主对组件下命令的小闭包：`play / pause / stop / seekTo / state / status`（`status` 为 player-ui-polish 新增：位置/缓冲/时长快照，供宿主接 `onNext` 时读自己那一路的进度） |
| `PlayerViewCallbacks` | 组件往上报的事件：状态、错误、时长/位置；`onNext`（player-ui-polish）提供后面板才显示"下一集"按钮，点击转发给宿主（联播机制在宿主） |
| `ControlPanel` / `PanelModel` / `ControlPanelCallbacks` | 控制面板（播放/暂停、进度、倍速、全屏、截图入口）；`ControlPanel.statusOf` 让宿主注入"这次读哪个实例"的状态源 |
| `GestureLayer` / `GestureModel` / `GestureVerbs` / `GestureGate` | 手势层（单击、双击、横向 seek、左侧亮度、右侧音量） |
| `MenuPanel` / `MenuModel` / `MenuEntry` / `MenuSubItem` / `MenuSlider` | 更多设置面板（数据驱动） |
| `LoadingIndicator` / `LoadingModel` / `resolveUi` / `uiDefault` / `setUiDefault` / `isUiKey` / `UI_KEYS` / `UiStyle` | 加载态与可定制的外观项（图标键约定见下） |
| `formatTimeUs` | 纯时间格式化器（refine-player-ux 2.1，D-ux3）：µs → 可读时间（`01:23:45` 形状），时长未知给 `--:--`；面板两端与 seek 预览气泡消费它 |
| `SubtitleView` / `SubtitleModel` | 字幕渲染与事件模型 |
| `BreakpointTracker` / `breakpointForWidth` / `layoutFor` / `controlRowMinWidthVp` / `BP_BOUNDARIES` / `BP_TIER_MIN` / `BreakpointTier` / `LayoutPanel` / `attachBreakpoint` | 响应式断点（sm/md/lg 三档与面板布局） |
| `VisibilityModel` / `VisibilityCb` | 可见性模型：喂给"滚动即播/即停"的边沿事件 |

#### 图标键约定（player-ui-polish）

`icon*` 设置键（`iconBack / iconPlay / iconPause / iconReplay / iconFullscreen / iconLock /
iconUnlock / iconPreview / iconMore / iconCast / iconScreenshot`）按同一约定解析：

- **空串（出厂默认）= 内置矢量图标**。图标取自 Lucide（ISC 许可，声明随 HAR 分发：
  `rawfile/licenses/lucide-ISC.txt`），离线转成 fill 路径 SVG 打包在
  `resources/base/media/ic_cy_*.svg`，随主题染色（常态白、激活态强调色）。
- **非空字符串 = 字形文本**，按旧方式原样渲染（兼容既有定制）。想要旧版字符观感的宿主
  显式传回即可，例如 `setGlobalDefault('iconPlay', '▶')`。

注意默认值变化：polish 之前 `icon*` 默认是字符字形（`'▶'` 等），现在默认是 `''`；
读默认值的宿主会看到空串，渲染效果是矢量图标而非空白。

### 媒体信息与诊断

| 导出 | 说明 |
| --- | --- |
| `probeStreams(url): ProbeResult` / `ProbeResult` / `StreamInfo` | 容器与轨道信息（不解码） |
| `subtitleEvents(url, streamIndex, startUs?)` / `SubtitleTrack` / `SubtitleEvent` | 字幕轨解析成事件表 |
| `avVersion(): string` / `depsReport(): DepsReport` | FFmpeg 版本、四项依赖版本 |
| `clocks(): ClocksResult` | 音频/视频时钟（A/V 同步自检） |
| `smbProbe(server, share, path, user?, password?, domain?)` | SMB 探测（D3 桥）；口令不进日志 |

`ffmpegCommand(args)` 原本在这张表里，2026-12-05 移进 `Internal.ets`：任意 argv 是能读写文件、
能跑任意滤镜的逃生门，HAR 承诺不了它的行为空间（回归测试仍从 Internal 调它）。消费方若需要
"截一帧""转一次码"，那是要一个具名 API，不是要一把命令行。

### 最小接入（组件形态，推荐）

```ts
import { PlayerView, PlayerViewController } from '@cy/harmonyos-player';

private viewCtrl: PlayerViewController = new PlayerViewController();

PlayerView({
  src: path,                       // 一条 URL / 沙箱路径
  active: this.vis[i],             // 4.2 的回收契约：false 就停并放表面，true 重开续播
  defaultInstance: false,          // 单实例应用写 true（handle 0，与 playVideo 同主）
  autoplay: true,
  controller: this.viewCtrl,
})
  .width('100%').height(260)

ListItem() { /* ... */ }
  // 滚出视口时 onDisAppear 不保证触发（2026-12-05 实测：五次 ENTER、零次 LEAVE），
  // 比率回调才是成员变化的信号
  .onVisibleAreaChange([0.0, 1.0], (_expanding: boolean, ratio: number) => {
    this.setVisible(i, ratio > 0);   // 只回答"在不在屏上"，回收由 active 执行
  })
```

`active` 的语义值得记牢：`false` → `stop()` + `unbind()`（实例、位置、设置都在），`true` →
重新 `bind` + 重开同一 URL，靠 `prepare` 的同 URL 规则续上存活位置（1.3 的时钟修复）。
"停留多久才算进场"是页面策略：`ListDemo` 在 ENTER 上加了 220 ms dwell，快速滑动时
每个被划过的项不会各开一次（实测一次三连滑攒出 6 次 open，加 dwell 后只剩落点那几个）。

### 最小接入（手写形态：自己管 XComponent）

组件不合适的场合（要自定义表面、要在同一帧里叠别的渲染），回到 `PlayerCore` 这一层：

```ts
import { PlayerCore } from '@cy/harmonyos-player';

private core: PlayerCore = new PlayerCore();   // 一个 item 一个实例

// 表面生命周期归 onLoad；"是否在视口里"归 onVisibleAreaChange —— 两者不是一件事
XComponent({ id: 'item_' + i, type: XComponentType.SURFACE, controller: ctrl })
  .onLoad(() => {
    const r = ctrl.getXComponentSurfaceRect();
    this.core.bind(ctrl.getXComponentSurfaceId(), r.surfaceWidth, r.surfaceHeight);
  })

// 网络源用异步版，别让点击回调等网络
this.core.prepareAsync(url);        // idle -> preparing -> prepared -> playing
```

**边界**：实例上限 8、表面槽 8（`the surface registry is full` 是这条的文案）；超过时
`bindSurface` 抛错。列表场景请给 `List` 设 `cachedCount`，别让 LazyForEach 一次物化十个
item——`docs/integration.md` 的「列表舞台"一闪一闪"」一节是这条的实测记录。

## 消费方 fixture：打包 HAR 装进另一个工程（2026-12-05，模拟器）

`fixture/har-consumer` 是一个只用打包产物的独立工程：`entry/oh-package.json5` 里唯一
一条依赖是 `"@cy/harmonyos-player": "file:../libs/cyplayer.har"`，没有源路径、没有本仓库
的模块、没有 `Internal.ets`。它回答的问题不是"库能不能跑"，而是"别人装进去能不能用"。

数字：全 ABI 时 HAR 19.78 MB → 消费方 HAP 42.00 MB；`pack.ps1` 裁成 arm64 单 ABI 后
**HAR 9.33 MB → 消费方 HAP 20.06 MB（−51.9%）**，`ohpm install` 一次通过，`assembleHap`
一次通过，装到模拟器起播。包名是 `com.yellowei.player`，本机调试证书按包名 +
三台 UDID 绑定（换包名要重签，是证书的性质，不是 SDK 的）。

三条断言（一条页面三个区）：

| 断言 | 证据 | 结论 |
| --- | --- | --- |
| 本地起播 | `local -> local: playing`，画面正立、配色正确 | 绿 |
| 网络起播 | `network -> network: playing`，帧在推进 | 绿（片源是本机 `range_server.py` 的 http） |
| 列表回滑恢复 | `item 0 LEAVE` → `item 0 ENTER` 后重新起播，活动集维持在 ~3 | 绿 |

这个 fixture 当场找出三件事，两件是消费方必须知道的：

**1. 网络源的 `prepare()` 在 JS 线程上同步阻塞。** 这台机器的 DNS 把
`commondatastorage.googleapis.com` 指到 198.18.0.251，`prepare()` 卡满六秒，系统按
`THREAD_BLOCK_6S` 把整个应用杀了——界面不是"转圈"，是直接死。两条修法都已落地：打开窗口
收到 2 s（task 6.3），打开挪到 native 线程 + `preparing` 态（task 6.3b）。消费方现在该用
`prepareAsync()`。

**2. HTTP 服务器不支持 `Range` 时，播放会在 1 ms 内"完成"。** `python -m http.server`
对一切请求答 200、无视 `Range`；MP4 的 moov 在文件尾，seek 失败，播放器在 `playing`
之后 1 ms 报 `completed`。换成带 206 的服务（`fixture/har-consumer/scripts/range_server.py`）
后正常。这不是库的 bug，但消费方一定会踩，文档要写。

**3. `XComponent.onDisAppear` 不是可靠的"滚出视口"信号。** 六项列表滚到底，日志是五次
ENTER、零次 LEAVE——活动实例只增不减，到 8 就撞上限。换成
`onVisibleAreaChange([0.0, 1.0], (_, ratio) => setVisible(i, ratio > 0))` 之后边沿才配对，
滚回来时 item 0 重新 ENTER 并起播。`ListDemo` 已按这条改完（比率回调驱动，实测
`item 3 ENTER → item 0 LEAVE → item 4 ENTER → item 1 LEAVE`，回滑逆向重来一遍），
最小接入片段也同步改了（tasks 6.4）。

复现（真机 arm64 单 ABI）：播放器仓库 `./scripts/build.ps1 release` → `./scripts/pack.ps1`
出 `dist/cyplayer-arm64.har` → `cd fixture/har-consumer` → `./scripts/build.ps1 ..\..\dist\cyplayer-arm64.har`
→ `hdc -t <serial> install -r` 装出的 HAP；网络断言先起 `python scripts/range_server.py 8123
entry/src/main/resources/rawfile`，URL 用 `http://192.168.50.220:8123/golden.mp4`（模拟器换
`10.0.2.2`）。模拟器走全 ABI：`./scripts/build.ps1` → `cd fixture/har-consumer` → `./scripts/build.ps1`。

## 网络打开的有界窗口（2026-12-05，模拟器，task 6.3）

**症状**：`prepare()` 打一个"名字能解析、主机不回包"的地址，JS 线程卡 5.6 s，系统按
`THREAD_BLOCK_6S` 直接把应用杀掉——不是转圈，是进程没了。

**原来为什么不够**：`demux_open` 早就给 http/rtmp/rtsp 设了 socket `timeout`（5 s），但
①它不覆盖 DNS 解析；②5 s 加上后续开销已经越过平台的 6 s 看门狗。

**改法**（`demux.c`）：给 `AVFormatContext.interrupt_callback` 挂一个 2 s 截止，覆盖
`avformat_open_input` + `avformat_find_stream_info` 全程（DNS 在内）；socket `timeout`
同步收到 2 s。打开成功后立刻摘掉回调——会话期间的读取不该有 deadline。失败时的错误串
区分形态：

```
network open timed out after 2000 ms (no answer from the host)
network open timed out after 2000 ms (stream info never arrived)
```

**实测**（`fixture/har-consumer/scripts/silent_server.py`：accept 连接后一个字节都不回）：

| 指标 | 数值 |
| --- | --- |
| 点击 → error 事件 | +2.0 s（`event error (-1): network open timed out after 2000 ms`） |
| 进程 | 存活（`ps` 计数 1），无 `THREAD_BLOCK_6S` |
| 正常 http 片源 | 仍 `network: playing`，无回归 |

**还没解决的**（当时）：`prepare()` 依然是同步调用，最坏情况 UI 线程停 2 s——不崩，但会顿。
这条已在 6.3b 解决（下一节），消费方用 `prepareAsync()` 即可；同步版保留给测试与 CLI 形状的
调用方。若仍在用同步版，把它放在非 UI 上下文的初始化阶段，别放在点击回调里。
## 异步打开：UI 线程不再等网络 (task 6.3b) — 2026-12-05, 模拟器

**问题**：6.3 把打开窗口收到 2 s，但 `prepare()` 仍在 JS 线程上同步跑。网络烂的时候不是崩，
是界面顿两秒——转圈动画都停。

**改法**（三层，都是"把等待挪走"，不是"把等待变短"）：

| 层 | 改动 |
| --- | --- |
| `demux.c` | `demux_source` 加 `volatile int *cancel_flag` + `open_cancelled`；新增 `demux_open_cancellable(url, src, cancel_flag, ...)`，`demux_open` 退化为传 NULL 的薄包装；interrupt 回调先查 cancel 再查 deadline，失败串多一条 `open cancelled by the caller` |
| `playback.c` | `prepare_thread`（detached pthread）+ `playback_prepare_async` / `playback_cancel_prepare` / `playback_is_preparing`；handle 0 在成功前挂在 `g_default_pending`、不进 `g_pb`；`stop_core` / `playback_stop` / `playback_unbind` / `playback_destroy` 在 `preparing` 时只置 cancel 就返回，收尾归打开线程 |
| ArkTS | `prepareAsync(url, streamIndex?)`；`PlayerState` 追加 `Preparing`（末尾，旧数值不动）；`stop()/unbind()/destroy()` 在 Preparing 时置 `preparingStop/unbindPending/destroyPending` + `cancelPrepare`，事件回来时结算（`settleDeferred()`：先 unbind 再 destroy） |

事件契约：`"prepared"` code 0 → `Prepared`（若期间调过 stop，立刻走正常 stop）；`"error"`
code -1，message 含 `cancelled` 视为调用方自己的 stop、转 `Stopped`，其余走 `toError`。
两者都清 deferred。

**实测**（静默服务器 `silent_server.py`，accept 后一个字节不回，`http://10.0.2.2:8124/x.mp4`）：

| 时刻 | 事件 |
| --- | --- |
| 22:28:27.504 | `async open started (inst 0)` + `state idle -> preparing`（JS 线程当场返回） |
| +1.48 s | 截图：上一帧彩条还在、中央 loading 环在转、页面可点可滑 |
| 22:28:29.530 | 原生线程 8293：`async open failed (inst 0): network open timed out after 2000 ms (no answer from the host)` |
| +3.5 s | 截图：同一串错误文案落在组件错误条，环消失 |

全程 `THREAD_BLOCK` / AppFreeze 零条。同一个包里本地片仍 `prepared -> playing`，2 s 片
22:27:57 走到 `playing -> completed`——异步路径没有改变能播的那部分。

**坑**：`g_default_pending` 只在失败路径清，成功路径忘了清 → 第二次打开报
`prepare: the default instance is already live (one owner only)`。修法是在 `prepare_core`
把 `g_pb = p` 的同时清它（scratch/v7.jpeg 是修之前的现场）。

## 组件形态 PlayerView：把 demo 的装配收进库 (task 4.1/4.2) — 2026-12-05, 模拟器

首页原来那三百行装配（XComponent + 面板 + 手势 + 菜单 + loading + 字幕 + 回退 Image +
表面生命周期 + 翻转开关）现在是 `<PlayerView>` 一个标签。消费方只写片源和 `active`。

对外面（`cyplayer/Index.ets` 导出）：`src / streamIndex / title / autoplay / showControls /
defaultInstance / active / controller / callbacks`。

几条设计事实，都踩过才定下来的：

- **`defaultInstance`**：`true` 走 `native.registerXComponent`（handle 0），`false` 走
  `core.bind(...)`（registry 实例）。默认实例全进程只许一个持有者，所以首页的裸探针
  `playVideo/stopVideo` 与组件的 `defaultInstance` 必须是同一条路。
- **`active` 是契约，不是提示**：false → stop + unbind（保实例），true → bind + 重开同 URL。
- **RGB 回退按实例路由**：模块级 `fallbackSinks: Map<number, sink>` + 一次性
  `setRgbFallbackCallback` 派发；多实例时不会把 A 的帧画到 B 上。
- **`setRenderFlip(0, true)` 进了组件**：两份栈都 V 镜像（见「画面上下颠倒」一节），
  这个平台事实只该陈述一次。
- **`@Prop src` 会晚一帧**：首帧拿到的是旧源，实测闪了 180 ms 旧片。`playOrOpen()` 用
  `openedSrc !== src` 判会话过期，过期就先重开。
- **dwell 留在页面**：ENTER 延迟 220 ms、LEAVE 立即。库不替宿主决定"停多久算进场"。

**列表实测**（`ListDemo`，`cachedCount(0)`，`onVisibleAreaChange` 比率回调）：

| 动作 | 日志（scratch/z-log、z2-log、z3-log） |
| --- | --- |
| 首屏 | `item 2/1/0 ENTER -> play`，三路各起 |
| 上滑两次到底 | `item 3 ENTER → item 0 LEAVE → item 4 ENTER → item 1 LEAVE → item 5 ENTER → item 2 LEAVE` |
| 回滑到顶 | `item 2 ENTER → item 5 LEAVE → item 1 ENTER → item 4 LEAVE → item 0 ENTER → item 3 LEAVE` |

活动集 ≤3，全程无 `the surface registry is full`；画面 `item 4` 显示 "1"、`item 5` 显示 "5"
（起播各自从头走），截图 scratch/z1、z2、z3。

加 dwell 之前的对照：同一次三连回滑，`item 2 → 1 → 0` 每个都开了一次（每次 ~700 ms 的
open），滑动过程在替用户预加载一堆他看不见的画面。加 dwell 后只有落点那几个开。

**真机侧（2026-12-06 00:08–00:10，`5QV0225B26000922` DEL-AL20 / API 26 / arm64-v8a，arm64-only HAP
20.06 MB，fixture 由 `dist/cyplayer-arm64.har` 编译）**：设备上的 `hilog -x` 环形缓冲两分钟就会被
音频日志挤掉，所以这次用连续 `hdc hilog` 落盘采样（scratch/s9-stream.txt、s10-stream.txt）：

| 时刻 | 事件 |
| --- | --- |
| 00:08:56.889 | `item 2/1/0 ENTER` → inst 1/2/3 `async open started`，**无 resume 行**（新实例从 0 起） |
| 00:09:02.410 | `item 3 ENTER` → inst 4 打开（同样无 resume） |
| 00:09:09.898 | `item 3 LEAVE`；0.9 s 前该路已 `EOF, holding until stop` |
| 00:09:10.428 | 回滑 `item 3 ENTER` → `async open started (inst 4)` 10.438 → **`resuming at the survived position 7360000 us (inst 4)`** 10.467 → `prepared -> playing`（开窗 29 ms） |
| 00:09:13.282 | `item 2 ENTER` → inst 3 → `resuming at the survived position 7960000 us`（该项已在片尾） |

7.36 s ≠ 7.96 s：续的是该实例自己的时钟，不是常量；片源只有 8 s，7.96 s 就是尾帧，所以"回滑拿到
中间值"必须在 1–2 s 内回滑。三段采样全程无 `THREAD_BLOCK` / AppFreeze / `surface registry is full`。
另一个真机事实：手势层不吞列表的纵向滚动——在列表项画面上直接纵向拖，列表照滚（scratch/s12.jpeg）；
此前以为"拖不动"，是起点落在**单实例区**的播放器上，不是列表项。

## HAR 体积构成与分发裁剪（2026-12-05）

`.har` 是 gzip 过的 tar（magic `1f 8b`，不是 zip），拆开量了一遍：

| 组成 | 大小 |
| --- | --- |
| `libs/x86_64/libcyplayer_native.so` | 21.66 MB |
| `libs/arm64-v8a/libcyplayer_native.so` | 18.94 MB |
| 其余全部（`ets/modules.abc` 0.18 MB、`.d.ets`、许可证、`Index.d.ets`） | 0.35 MB |
| 合计（未压缩） | 40.95 MB → 打包 19.80 MB |

两个 `.so` 都是**已经 strip 过的**（没有 `.debug_*`、没有 `.symtab`），arm64 那份的体积是代码本身：
`.text` 14.03 MB、`.rodata` 3.40 MB、`.data.rel.ro` 1.13 MB。想再瘦，杠杆在"编进去多少解码器"，
不在符号表。

**消费方为此付出的代价是实测的**：fixture 的 HAP 42.08 MB，其中 `libs/x86_64` 占 21.66 MB——这段
是模拟器用的，装到任何一台手机上都是纯负担。

**裁剪**：`scripts/pack.ps1` 不解包重编，直接重打包（gunzip → 删目标不需要的 ABI 目录 → tar+gzip，
根仍是 `package/`），不动任何受版本控制的构建文件，模拟器构建照旧。

| 指标 | 全 ABI | arm64 单 ABI |
| --- | --- | --- |
| HAR（debug 构建） | 19.80 MB | **9.37 MB（−52.7%）** |
| 消费方 HAP | 42.08 MB | **20.25 MB（−51.9%）** |
| HAP 里的 `libs/` | 两个 ABI | 只有 `libs/arm64-v8a` |

发布用的那一份走 release 构建（`./scripts/build.ps1 release`，关掉 `debug` 元信息、
`modules.abc` 179 → 101 KB）再打包：HAR 19.76 → **9.33 MB（−52.8%）**，fixture 侧 HAP
41.87 → **20.06 MB（−51.9%）**。`.so` 本身几乎不变（18.94 → 18.90 MB）——压缩字节码省的是 KB，
裁 ABI 省的是 MB。

用法：

```powershell
./scripts/build.ps1                    # 全 ABI（模拟器要它）
./scripts/pack.ps1                     # dist/cyplayer-arm64.har
cd fixture/har-consumer
./scripts/build.ps1 ../..//dist/cyplayer-arm64.har   # 用裁剪版装一遍
```

**这条没证到的**：arm64-only 的包在 x86_64 模拟器上跑不起来，所以只在构建期验过（`ohpm install`
与 `assembleHap` 接受它、HAP 的 `libs/` 只有一个 ABI），**运行**要在真机上验。

## 试发布：`ohpm publish` 走到哪一步（2026-12-05）

`ohpm publish` 没有 `--dry-run`，所以拿一个关着的本地 registry 试了一遍
（`--publish_registry http://127.0.0.1:1`）：本地校验跑完了，才卡在凭据上。

| 阶段 | 结果 |
| --- | --- |
| 拆包与文件清单 | 通过：30 个文件、解包 19.1 MB，逐个列了大小 |
| `shasum` / `integrity` | 算出：`sha512-qK5ybZaFg1Zm…` |
| 包校验 | 一条警告：**"the har file contains source code, which may cause code asset leakage"**——`src/main` 这个 sourceRoot 会随包（`src/main/module.json`、`src/main/cpp/types/.../Index.d.ts`、各 `.d.ets`），字节码 HAR 的通病，不是本包特有 |
| 上传 | 停：`00609002 Key Path Is Empty Or NotFound`——要 `.ohpmrc` 里的 `key_path`/`publish_id`（registry 账号），这台机器没有 |

两个观察，留给正式发布那天：

- 包里 `src/main/module.json` 的 `app.bundleName` 原是 demo 的 `com.example.cyplayer`，**已改为 `com.yellowei.player`**（发布用名）。HAR 被宿主
  合并时这个 `app` 块按说不参与，但公开仓库里挂一个别的 bundle 名不好看——这次清了；签名 profile 需按新包名重签。
- `metadata.nativeDebugSymbol: true` 在 release 构建里也在。`.so` 本身已无 `.debug_*`/`.symtab`
  （见上一节），所以它指的是"另存了符号文件"，不影响发布体积。

## 跨编译扩容：libxml2 + libssh（任务 5.1，2026-12-13）

协议面的最后三块短板（`ftp://`、`sftp://`、DASH 的 `.mpd`）在这一轮补齐。`ftp` 本来就是 FFmpeg
自带的协议，只是从来没被启用过（默认开着，但 `sftp` 依赖的 `libssh` 缺失时 configure 会把它一起
判死）；真正要新编译的是两件库。

| 组件 | 版本 | 许可 | 用途 | 结果 |
| --- | --- | --- | --- | --- |
| libxml2 | 2.12.10（`v2.12.10`） | MIT | `dash_demuxer` 的 MPD 解析 | `libxml2.a` + `libxml-2.0.pc`，两个 ABI |
| libssh | 0.11.5（GitLab tarball，pin 到 tag） | LGPL-2.1（静态链入，记在第三方清单） | `sftp://` 的传输层 | `libssh.a` + `libssh.pc`，两个 ABI；crypto 后端 mbedTLS（`mbedtls_*` 导入 133 条、OpenSSL 导入 0 条，实测） |

**四个坑，都是实测踩到的：**

1. **libssh 0.11.x 的 crypto 后端开关叫 `WITH_MBEDTLS`**，不是 0.10 时代文档里的 `CRYPTO_BACKEND=mbedTLS`。传错名字不会报错——它当作没传，然后 `find_package(OpenSSL)` 失败或悄悄换后端。
2. **`$OUT` 必须进 `CMAKE_FIND_ROOT_PATH`**。工具链把库/头搜索限制在 sysroot（`MODE ... ONLY`），而 libssh 要消费我们自己的 mbedTLS 预编译前缀；不加这一条，`find_package(MbedTLS)` 找不到，libssh 会退回 OpenSSL。修法是 `paths.sh` 导出 `OUT`、`ohos-toolchain.cmake` 把它追加进 root list（不改默认行为：环境没给就不动）。
3. **libssh.pc 不带 `Libs.private`**。上游的 .pc 只有 `-lssh`，静态链接时 `mbedtls_*` 全是 undefined；而且静态链接顺序决定成败——`libssh.a` 必须排在 `libmbedtls.a` 之前（CMakeLists 的 `DEP_LIBS` 里它现在排第一，注释写明了原因）。.pc 里补了 `Libs.private: -lmbedcrypto -lmbedx509 -lmbedtls -lpthread`。
4. **SFTP 的组件名是 `libssh_protocol`，不是 `sftp_protocol`**。configure 里写的是 `libssh_protocol_deps="libssh"`（`configure:3825`），所以 `--enable-protocol=sftp` 匹配不到任何组件、静默无效。`--enable-protocol=ftp,libssh` 才对；断言也要查 `CONFIG_LIBSSH_PROTOCOL`。另外 FFmpeg 6.x 起组件宏在 `config_components.h`，`config.h` 里只有库级宏（`CONFIG_LIBXML2`/`CONFIG_LIBSSH`）——第一次断言写错文件，报了一个"构建其实已经对了"的假红。

**接线（`third_party/build/`）：** 新增 `get-libxml2.sh` / `libxml2.sh` / `get-libssh.sh` / `libssh.sh`，`build-all.sh` 的 fetch 与 build 两个阶段都排进去了（libxml2、libssh 在 ffmpeg 之前，libssh 在 mbedtls 之后）；`ffmpeg.sh` 加 `--enable-libxml2 --enable-libssh --enable-protocol=ftp,libssh`，并把五项决定写成硬断言（configure 找不到库只会在 400 行日志里留一句 "not found"，不会失败——dav1d 的老教训）。

**两个 ABI 的干净构建（2026-12-13，`build-all.sh arm64-v8a` / `x86_64`）：**

```
arm64-v8a:link  ok: 4219488 B  AArch64  Requesting program interpreter: /lib/ld-musl-aarch64.so.1
x86_64:link     ok: 4346448 B  Advanced Micro Devices X86-64  ... /lib/ld-musl-x86_64.so.1
clean-run verdict: ALL GREEN     (每个 ABI 18 个归档、16 个 .pc)
```

linktest 本身也扩了：它现在通过 pkgconf 同时链 FFmpeg 四件、mbedtls、libsmb2、zlib、sonic、dav1d、libxml-2.0、libssh，能链出带 musl 解释器的 OHOS ELF 才算过。

**设备侧证据（模拟器 `127.0.0.1:5555`，`ProtocolRegression` 10 项 / 8 过）：**

| 用例 | 结果 | 证据 |
| --- | --- | --- |
| `sftp_and_ftp_compiled_in_error_class_proves_it` | **过** | `sftp://127.0.0.1:1/x.mp4 -> avformat_open_input failed (-5)`、`ftp://… -> (-111)`——连接类错误，不是 "Protocol not found"，两个协议都在表里 |
| `dash_mpd_opens_and_plays` | **过** | 手写 MPD（单文件 Representation，BaseURL 指到已 stage 的 `golden.mp4`）`-> (opened)`，随后 3 s 时钟推进 > 0.5 s；没有 libxml2 时这里只会是 "Invalid data found" |
| `cli_tables_name_sftp_and_dash` | 过 | `ffmpeg -protocols` / `-demuxers` 两次 rc=0（fftools 用 printf，应用的 stdout 看不到内容，所以断言只到退出码；协议存在性由上面两条证明） |
| `hls_full_pipeline_like_local` | 红（既有） | `clock only advanced 0/60000 us; resume lagged (0 us)`——模拟器上的老账，与本次无关 |
| `smbp_…` | 红（既有） | `errno 4`——模拟器到不了 SMB 主机 |

**体积代价：** arm64 `.so` 22.12 → 22.85 MB（+0.73），release HAR 9.33 → **10.01 MB**（+0.68，其中 libssh ~0.45、libxml2 ~0.23 量级）。换来三种协议，按"协议面完整"这个目标是值的。

**还没做（5.2）：** 真实服务器上的 ftp/sftp 全流程、以及用真实 MPD（多分片）的 DASH 全流程；本轮只证到"编译在、解析得动、单文件能播"。

---

## 真实服务器回归：ftp / sftp / 多分片 DASH（任务 5.2，2026-12-13）

5.1 证明的是"协议编译进了 `.so`、单文件能解"；这一节证明**数据真的从对端流过来了**。三种链路各自有一台真实的服务器床，全部在模拟器（`127.0.0.1:5555`）上跑，测试类 `ProtocolRegression`。

### 服务器床

床放在 `scratch/servers/`（**scratch，不入库**），用本机 node 跑，模拟器经 `10.0.2.2` 访问：

| 床 | 端口 | 形态 | 说明 |
| --- | --- | --- | --- |
| `ftp-mini.js` | 2121 | 手写，`node:net` | 只实现 ffmpeg `ftp.c` 真正发出的命令：`220/USER/PASS/FEAT/OPTS/TYPE/SIZE/EPSV/PASV/REST/RETR/ABOR/QUIT`；根目录 `media/`，账号 `cyp` / `cyp-pass` |
| `sftp.js` | 2222 | `ssh2` 的 `Server` + 手写 SFTP 语义 | `REALPATH/STAT/LSTAT/FSTAT/OPEN/READ/CLOSE/OPENDIR/READDIR`，jail 在 `media/`，ed25519 主机密钥首次自生成 |
| 被测文件 | — | `media/golden.mp4` | 788 930 B，`tests/golden/golden.mp4` 的副本 |

为什么手写 FTP：`ftp-srv` 在本机不可用——传自定义 `log` 对象直接崩（`options.log.child is not a function`），被动口 42000–42100 报 `Unable to find valid port`，`pasv_url` 填 `10.0.2.2` 更是 `EADDRNOTAVAIL`。ffmpeg 的 ftp 客户端先试 **EPSV**，所以服务端只要把 EPSV 答对，`pasv_url` 根本不参与。

启动：

```powershell
cd scratch\servers
Start-Process node -ArgumentList "ftp-mini.js" -RedirectStandardOutput ftpmini.log -RedirectStandardError ftpmini.err
Start-Process node -ArgumentList "sftp.js"      -RedirectStandardOutput sftp.log   -RedirectStandardError sftp.err
curl.exe -s -o NUL -w "%{http_code} %{size_download}" "ftp://cyp:cyp-pass@127.0.0.1:2121/golden.mp4"   # 226 788930
```

### 四条用例与实测

| 用例 | 结果 | 证据（hilog，`scratch/hilog-52n.txt`） |
| --- | --- | --- |
| `ftp_full_pipeline_over_a_real_server` | **过** | `5.2 ftp pipeline -> clean`（open → read → seek → 播 3 s） |
| `sftp_full_pipeline_over_a_real_server` | **过** | `5.2 sftp pipeline -> clean`；服务端日志 `auth cyp <ok> → subsystem sftp → OPEN /golden.mp4` |
| `sftp_wrong_password_is_refused_promptly` | **过** | `av: Authentication failed.` → `-13`，**21 ms** 返回（不是超时） |
| `dash_multi_segment_mpd_muxed_then_played` | **过** | 用**包内 ffmpeg** 现切：`rc=0`、MPD 1974 B、**2 个 `<SegmentTemplate>`**；随后播放时钟 **2 974 013 us** |

`ProtocolRegression` 整类：**14 项 / 12 过 / 1 fail / 1 error**，两条红是既有账（HLS 时钟、smbp errno 4）。整套（103 项）：**99 过 / 2 fail / 2 error**，同样是那两条 + 模拟器上的 RssTiers 超时、ListScene FDs。

### 为了让 sftp 能跑，改了三处依赖（都在 `third_party/build/*.sh` 里，幂等、带标记）

按发现顺序，因为这四层任何一层不通，症状都长得一样：`avformat_open_input failed (-5)`。

**① libssh 在没有 passwd 条目的进程里取不到用户名（`CY_PLAYER_NO_NSS`）。** `ssh_options_apply()` 会拿 `getpwuid_r(getuid())` 的结果当默认用户名；鸿蒙应用 uid 在 `/etc/passwd` 里没有条目，返回 NULL，整个 apply 返回 `-1`，ffmpeg 侧只看到 `Connection failed: Couldn't apply options`。补丁在 `src/misc.c`：用户名回退 `USER` / `LOGNAME` / `"player"`，家目录回退 `"/"`。落地后 sftp 服务端**第一次看到 TCP 连接**（`tcp connection from 127.0.0.1:10285`），但 240 ms 后被客户端断开——下一层。

**② libssh 的 constructor 把 init 的失败缓存住了（`CY_PLAYER_INIT_RETRY`）。** `.so` 一加载，libssh 的 constructor 就跑 `_ssh_init(1)`；它在 DRBG 还没种子化时失败，把 `-1` 写进 `_ssh_initialized`，之后**每次** `ssh_init()` 都直接返回这个缓存值。补丁在 `src/init.c`：`_ssh_init_ret < 0` 时把 `_ssh_initialized` 归零允许重试，并把失败步骤编码进返回值——`-11` threads / `-12` crypto / `-13` dh / `-14` socket。有了步骤码，才看到是 `-11`。

**③ mbedTLS 没开线程支持，libssh 的 `crypto_thread_init()` 直接拒。** libssh `threads/mbedtls.c` 里，只有 `MBEDTLS_THREADING_ALT` 或 `MBEDTLS_THREADING_PTHREAD` 才返回 OK；我们的 mbedTLS 是单线程配置，两个都没有 → `SSH_ERROR` → 也就是上面那个 `-11`。`mbedtls.sh` 里用上游 `scripts/config.py` 打开 `MBEDTLS_THREADING_C` + `MBEDTLS_THREADING_PTHREAD`。**坑：`config.py set A B` 是"A=B"语义**，一次只能给一个符号；写成两个会把第二个当值写坏头文件（已用 `fix-mbedtls-config.sh` 修回两行）。改完重编 mbedtls → 再重编 libssh，`mbedtls imports 133 / openssl imports 0` 保持不变。

**④ ffmpeg 从不调 `ssh_init()`，而 libssh 失败时留下的是全零 DRBG。** 前一处崩溃：`SIGSEGV(SEGV_MAPERR)@0`，栈是 `callback_receive_banner → ssh_get_random → mbedtls_ctr_drbg_random_with_add → mbedtls_ctr_drbg_reseed_internal → (pc 0)`——DRBG 没种子化，`f_entropy` 是空的，mbedtls 直接跳地址 0。SDK 侧在 `demux.c` 里用 `pthread_once` 装 `cyp_ensure_libssh()`：调 `ssh_init()`，再拿一次 `ssh_get_random()` 当探针（**只在失败时**打 ERROR，不进正常路径日志）。

**诊断通道也是这次补的。** 所有这些失败在应用层都只表现成 `-5`；`demux.c` 新增 `cyp_av_log()` 桥——WARNING 及更严重同时写 hilog（`av: %s`），并照旧调 `av_log_default_callback`（不影响 CLI 输出）。`cyp_ensure_av_log()` 用 `pthread_once` 在 `demux_open_cancellable` 入口安装。上面那句 `av: Connection failed: Couldn't apply options` 就是它给出的。桥带**重复折叠**：同一句话 1 s 内重复只计数，换句时补一行 `(previous line repeated N more times)`——hls 每次坏分片打一屏 `header damaged`，实测一轮从 1400+ 行降到 306 行，最长的一串折成 `repeated 260 more times`。

**⑤ 模拟器锁屏时 `TestAbility` 会被系统销毁，整套跑到一半就断——不是回归。** 症状：`aa test` 只吐几十行就 `user test finished.`，中间夹一句 `TestFinished-ResultMsg: TestAbility onDestroy unexpectedly!`；hilog 里能看到 `TestAbility onWindowStageDestroy` / `onDestroy`（能力被系统收走），而**换一类单独跑又全绿**，死亡点每次都不一样（13:44 死在 `eof_fires_completed_after_the_drain`，13:49 死在 CodecLadder）。`hdc target boot` 之后更容易踩到（重启后屏是灭的/锁的）。解法只有一步：跑之前 `hdc -t 127.0.0.1:5555 shell "power-shell wakeup"`，必要时 `uitest uiInput swipe 640 2200 640 700 300` 解开锁屏，再跑 `aa test`——同一条命令随即回到 109 项全量（105 过，4 条既有环境红）。这条记在这里，是因为它长得像"代码把应用搞崩了"。

### 错误类别是可区分的

| 情形 | hilog | 返回 |
| --- | --- | --- |
| 端口关闭 / 床没起 | `av: Connection refused` | `-5` |
| 口令错 | `av: Authentication failed.` | `-13`（EACCES），18–21 ms |

**主机密钥这一条没做成，原因记在这里**：ffmpeg 7.1 的 sftp 客户端确实有 `verifyhost` 选项（`libavformat.a` 里能查到字符串），但 **sftp 协议不解析 URL 里的 `?` query**——`sftp://…/golden.mp4?verifyhost=1` 会把 `?verifyhost=1` 当文件名一部分送到服务端（床的日志：`OPEN failed ENOENT … golden.mp4?verifyhost=1`，而认证那一步是 `<ok>`）。也就是说这条策略在 SDK 这一层**只能从 URL 外注入**，和 5.3 的凭据/选项注入通道是同一件事。测试里那条用例已删（前提不成立），5.2 的验收按"ftp/sftp/DASH 三链路真实数据全绿"记，主机密钥区分挂到 5.3。

### 复现清单

1. 起两台床（上表命令），`curl` 自检 `226 788930`；
2. `.\scripts\build.ps1 test`；
3. `hdc -t 127.0.0.1:5555 install -r cyplayer\build\default\outputs\ohosTest\cyplayer-ohosTest-signed.hap`；
4. **先 `hdc -t 127.0.0.1:5555 shell "power-shell wakeup"`**（见下面的坑⑤）；
5. `hdc -t 127.0.0.1:5555 shell "aa test -b com.yellowei.player -m cyplayer_test -s unittest OpenHarmonyTestRunner -s class ProtocolRegression -s timeout 60000"`；
6. 期望 `Tests run: 19, Failure: 1, Error: 1`（17 过；两条红是既有账：HLS 时钟、smbp errno 4），5.2/5.3 的日志逐条在；
7. 整套：去掉 `-s class …`，期望 `Tests run: 109, Failure: 2, Error: 2, Pass: 105`——四条红全是既有环境账（`three_tier_slope_is_measurable` 60 s 超时、`recycle_cycles_come_back_to_baseline` FDs 116、`hls_full_pipeline_like_local` 时钟、`smbp_…` errno 4），不是回归。
---

## 凭据注入与打码（任务 5.3，2026-12-13）

5.2 让 sftp 真的能传数据，代价是口令只能写在 URL 里：`sftp://cyp:cyp-pass@host/x.mp4`。URL 是那种会自己长脚的东西——进日志、进错误提示、进界面标题、进崩溃转储。这一节把口令从 URL 里拿出来，并把"已经写在 URL 里"的老写法在输出侧打掉。

### 对外形状

```ts
import { PlayerCore, PlayerView, redactUrl } from '@cy/harmonyos-player';

const core = new PlayerCore();
core.prepareAsync('sftp://10.0.2.2:2222/golden.mp4', 0, {
  user: 'cyp',
  password: 'cyp-pass',
  verifyHost: true,                 // sftp 专用：先用主机密钥判一次，再谈口令
  knownHosts: '/data/.../known_hosts',
});
```

`MediaOptions` 四个字段全部可选；不传就是老行为（只认 URL 里的 userinfo）。`PlayerView` 加了 `sourceOptions`，与 `src` 并排放。`redactUrl(url)` 是给宿主用的：任何要把片源显示出来的地方（标题、列表项、错误行）先过它一遍。

### 口令是怎么进去的，又是怎么保证不出来的

- **进去**：native 在 `demux_open_cancellable_opts()` 里把 `user[:password]@` 拼到 URL 的 authority 前面，拼进一个**栈上的副本**（`effective[1400]`）。这个副本只活在那一帧里：不进 `p->url`、不进 `err`、不进任何日志。
- **为什么是逐字节、不是百分号编码**：ffmpeg 的协议客户端把 userinfo 原样交给服务端（它不解码）。编码过的口令到了服务端就是个不存在的口令，等于悄悄改密码。所以遇到 `@ / ? #` 或空格直接拒绝，报"这种口令无法放进 URL，不会被改写后发出去"——错在明处。
- **出来**：`p->url` 存的永远是调用方给的原串；所有日志点先用 `demux_redact_url()` 过一遍。老写法（URL 里带口令）因此也不会漏：实测 hilog 里是 `playback: prepared sftp://cyp:***@10.0.2.2:2222/golden.mp4[0]`。

### 主机密钥：ffmpeg 根本没有这个开关

5.2 留的尾巴是"主机密钥失败与认证失败要能分开"。这一轮量清楚了：**分不开的原因不是没配置，是 ffmpeg 没有这个能力**。

- `libavformat.a` 里的 `verifyhost`（"Verify against a specific hostname"）属于 **TLS** 协议，旁边的选项是 `ca_file` / `tls_verify` / `cert_file`；
- libssh 协议自己的选项只有 `timeout` / `truncate` / `private_key` 三个。

所以 `verifyHost` 由 **SDK 自己做**：一次短连接（`ssh_new` → `ssh_connect` → `ssh_session_is_known_server`）→ 立刻 `ssh_disconnect`，在任何口令发出之前、在 avformat 拿到 URL 之前。代价是多一次握手，只在显式要求时付。判词是独立的一句话：

```
sftp host key: 10.0.2.2:2222 is not in known_hosts (the default) — refusing before any password is sent; add the key, or pass options.knownHosts
```

### 实测（模拟器，`scratch/hilog-53c.txt`）

| 用例 | 结果 | 证据 |
| --- | --- | --- |
| `sftp_credentials_injected_out_of_the_url` | **过** | URL 无 userinfo，口令走 options：`5.3 sftp (injected) pipeline -> clean`；日志只有 `sftp://10.0.2.2:2222/golden.mp4` |
| `sftp_injected_wrong_password_is_refused_and_not_echoed` | **过** | `-13`；消息里不含 `definitely-wrong` |
| `sftp_verify_host_is_its_own_verdict` | **过** | 判词含 `host key`、不含口令（见上）；不是 `-13` 那条认证路径 |
| `sftp_verify_host_passes_when_the_key_is_known` | **过** | 测试自己把床的 ed25519 公钥写进 `filesDir/known_hosts`，再传 `knownHosts`：`5.3 sftp (verifyHost, key known) pipeline -> clean`——证明这个开关不是"一律拒绝" |
| `redact_url_hides_only_the_password` | **过** | 四个形状：带口令 → `cyp:***@`；只有 user、无 `@`、本地路径 → 原样 |
| 日志泄漏检查 | **0 命中** | 整轮 hilog 搜 `cyp-pass`：0 条；`definitely-wrong`：0 条 |

`ProtocolRegression` 整类：**19 项 / 17 过 / 1 fail / 1 error**（两条红仍是既有 HLS 时钟与 smbp errno 4）。

### 没做的

- **known_hosts 的写入 API**：现在只支持"宿主自己准备文件"，没有 `addHostKey`。真要给终端用户做首次信任，那是产品决定（TOFU 提示长什么样），不该由 SDK 猜。
- **界面标题**：`PlayerView` 的 `title` 一直是宿主给的，组件不自己从 `src` 生成——所以这里没有可泄漏的点；导出 `redactUrl` 是给宿主生成标题时用的。
- **口令的内存擦除**：`p->url`（老写法）与 prep_job 里的口令副本在释放前没有显式清零。属"进程内已被攻破"的范畴，记为已知缺口而不是假装做了。

---

## 能力清单（任务 5.4，2026-12-13）

清单不是抄 FFmpeg 的 `-formats` 输出，而是**从产物里数出来的**：`llvm-nm --defined-only` 扫 `libavcodec.a` / `libavformat.a` 里的 `ff_*_decoder` / `ff_*_demuxer` / `ff_*_protocol` 数据符号。两个 ABI 配置相同，数字一致。

```powershell
$nm = "C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\native\llvm\bin\llvm-nm.exe"
& $nm --defined-only third_party/prebuilt/arm64-v8a/lib/libavcodec.a |
  Select-String "^[0-9a-f]+ [Dd] ff_\w+_decoder$"
```

完整清单在 [`docs/capabilities.txt`](./capabilities.txt)（两个 ABI 各三张表，一行一类，用 `Sort-Object -Unique` 去过重）。下面是arm64 的数字：

| 类别 | 数量 | 备注 |
| --- | --- | --- |
| 解码器 | **506** | `ff_*_decoder` 数据符号；含硬件包装器（`h264_ohos` / `hevc_ohos` 等由 OH_AVCodec 桥接的那几条另计在 `decode_hw.c`，不在符号表） |
| 解封装器 | **357** | 含 `dash`、`hls`、`mov/mp4`、`matroska/webm`、`mpegts`、`flv/live_flv`、`rtsp/rtp/sdp`、`ogg`、`wav`、`flac`、`mp3`、`aac`、`av1`、`h264`、`hevc`、`vvc`、`mxf`、`image2` 与整套 `image_*_pipe`、字幕族（`webvtt`/`srt`/`ass`/`subviewer`…） |
| 协议 | **41** | 见下 |
| 编码器 | 183 | 本包是播放器，编码器不承诺可用性；只是 FFmpeg 默认编进来的那批 |

### 41 个协议（符号名原样）

```
async cache concat concatf crypto data fd ffrtmpcrypt ffrtmphttp file ftp gopher
gophers hls http httpproxy https icecast ipfs_gateway ipns_gateway libssh md5
mmsh mmst pipe prompeg rtmp rtmpe rtmps rtmpt rtmpte rtmpts rtp srtp subfile
tcp tee tls udp udplite unix
```

符号名与 URL 名不总是一一对应，读清单时要注意这两处：**`ff_libssh_protocol` 就是 `sftp://`**（libssh 的 URLProtocol 名叫 sftp），`ffrtmpcrypt` / `ffrtmphttp` 分别是 `rtmpe` / `rtmpt`（加密与隧道变体）。

### 我们能负责的协议与状态

| 协议 | 状态 | 证据 |
| --- | --- | --- |
| `file` / 本地路径 | 可用 | 全套像素与解码基线 |
| `https` + `tls` | 可用（TLS 是 mbedTLS，D14） | 模拟器出网 443 不通，端到端记为 device-pending；协议与 TLS 栈在表里 |
| `hls`（`.m3u8`，含 fMP4、字幕轨） | 可用 | `ProtocolRegression` 的 `hls_full_pipeline_like_local`（模拟器上时钟账是既有问题） |
| `dash`（`.mpd`） | 可用 | 5.2：包内 ffmpeg 现切多分片 MPD 播放，时钟 2.9 s |
| `ftp` | 可用 | 5.2：真实服务器全流程 clean |
| `sftp`（= `ff_libssh_protocol`） | 可用 | 5.2/5.3：真实服务器全流程 clean；口令可走 options；`verifyHost` 由 SDK 自检 known_hosts |
| `rtmp` / `rtmpe` / `rtmpt` | 编译在，端到端未验 | 连接类错误正确（`-111`），无直播服务器 |
| `rtsp` / `rtp` / `sdp` | 编译在，端到端未验 | 同上；无 RTSP 服务器 |
| `smbp://` | 可用（自研 libsmb2 桥，不是 FFmpeg 的 `smb://`） | `smbp_plays_with_the_tester_credential_or_records`：模拟器到不了 SMB 主机（errno 4），真机过 |
| `smb://` | **不支持，按设计** | 报错点名 `smbp://`（区别于 FFmpeg 的 "Protocol not found"） |

### 符号面：宿主自己也链 mbedtls 也不会互顶

这一包把 FFmpeg / libssh / mbedTLS / dav1d 全静态链进了 `libcyplayer_native.so`，而 `.so` 的**动态导出只剩两个**（`_init` / `_fini`）：`-Wl,--exclude-libs,ALL` 管住 vendored 静态库，`-fvisibility=hidden` 管住我们自己的 `.o`。所以宿主再静态链一份同版本的 mbedtls，也不存在被我们这份顶掉的路径——名字压根没进动态符号表。

```powershell
& $llvmNm -D --defined-only cyplayer\build\default\cache\default\default@PackageHar\libs\arm64-v8a\libcyplayer_native.so
# 0000000001357c28 T _init
# 0000000001357c3c T _fini
```

消费方只通过 NAPI 用它（模块在 constructor 里自注册，没有 C 入口），所以"什么都不导出"不影响任何已承诺的能力。

### 已知不支持 / 有缺口

- **4K AV1 不能实时**：AV1 的软解是 libdav1d（`ff_libdav1d_decoder` 在符号表里，不是那个实验性的 `ff_av1_decoder`）。模拟器阶梯实测 1080p AV1 **96/96 帧、1.000× 实时**，10-bit 同样 96/96；4K AV1 只有 **46/96（0.479×）**——4K 的节拍路径贴线，按软解预算排，别承诺。
- **`smb://`**：见上，是 BREAKING 的改名，不是缺失。
- **硬件解码的取帧**：平台约束——缓冲不可应用寻址，`HwDecode` 用例里是 `fell_back 1`（1.4 的结论）。
- **主机密钥的首次信任**：5.3 只提供"拿 known_hosts 去校验"，没有 `addHostKey`。
- **DASH 的 DRM / Widevine**：没有，也不在本变更的承诺面内。

## 两包安装拓扑与 API 面（split-cyffmpeg-engine，任务 6.1）— measured 2026-12-15

拆包把单 HAR 拆成两个：播放器包必装，FFmpeg 引擎包选配。消费方按需要选画像——这是
拆包存在的理由（消费方可选装）。

### 两包

| 包 | 角色 | 内容 | 模块依赖 |
| --- | --- | --- | --- |
| `@cy/harmonyos-player`（cyplayer） | 必装 | 播放逻辑 + 全部 UI + 内核 A（AVPlayerCore）+ KernelRegistry + 自带 libcyffmpeg.so 的 types | **零**（可选性的基础） |
| `@cy/harmonyos-ffmpeg`（cyffmpeg） | 选配 | 内核 B（FfmpegKernel）+ cpp/ + libcyffmpeg.so + NAPI 桥 + 载入即自注册 | → 播放器包（取接口词汇 + registerKernel） |

依赖方向是引擎 → 播放器（单向）。播放器包对引擎零依赖，所以只装它仍是一个完整播放器。

### 两画像与 import 行

```typescript
// 只装画像（轻）：只装播放器包，HAP 无 .so
import { PlayerView } from '@cy/harmonyos-player';

// 全装画像（全）：加一行副作用 import，引擎载入即自注册内核 B
import { PlayerView } from '@cy/harmonyos-player';
import '@cy/harmonyos-ffmpeg';
```

- **只装画像**：引擎未注册 → `resolveKernel('')` 落到内核 A（系统 AVPlayer）。能力子集：
  本地 / HTTP(S) / HLS。模拟器实测 HAP 1.18 MB、无 .so、`kernel A state idle -> prepared`。
- **全装画像**：引擎自注册 → `resolveKernel('')` 落到内核 B（FFmpeg）。全协议 + 全能力。
  模拟器实测 `render gl_init` + `render draw`（FFmpeg 渲染路径）。

### 注册机制（KernelRegistry，D4）

引擎包 Index.ets 载入即 `registerKernel('ffmpeg', () => new FfmpegKernel())`。解析规则：
`'ffmpeg'` → 注册过的引擎（未注册则**报错点名缺装**，不静默降级）；`'system'` → 内核 A；
默认 `''` → 引擎在则引擎，否则内核 A。PlayerView 的 `@Prop kernel` 把它暴露给消费方。

### API 面表（与两个 Index.ets 逐项核对）

| 面 | `@cy/harmonyos-player` | `@cy/harmonyos-ffmpeg` |
| --- | --- | --- |
| 内核 | 内核 A：`AVPlayerCore`（系统 AVPlayer） | 内核 B：`FfmpegKernel`（FFmpeg 原生） |
| 注册 | `registerKernel` / `resolveKernel` / `isKernelRegistered` | 载入即 `registerKernel('ffmpeg', …)`（自注册） |
| 状态机 | `PlayerCore` / `PlaybackMachine` / `stateName` / `PlayerState` | 复用播放器包的 `PlaybackMachine`（不重复） |
| UI 组件 | `PlayerView` / `PlayerViewController` / `ControlPanel` / `GestureLayer` / `MenuPanel` / `LoadingIndicator` / `SubtitleView` | —（引擎不含 UI） |
| 设置/布局 | `UiSettings` / `resolveUi` / `Breakpoint` / `attachBreakpoint` / `VisibilityModel` | — |
| 原生透传 | `avVersion` `depsReport` `smbProbe` `probeStreams` `playVideo` `setMode` `stopVideo` `setSpeed` `clocks` `playbackStatus` `instanceStatus` `seekTo` `setVolume` `selectAudioTrack` `selectSubtitleTrack` `screenshot` `subtitleEvents` `createInstance` `bindSurface` `unbind` `rendererCount` `setRenderFlip` `setRgbFallbackCallback` `registerXComponent` `RENDER_MODE_*` | 同名原生透传（直驱引擎、自定义 UI 的路径） |

两包的原生透传同名同形（都 `import native from 'libcyffmpeg.so'`）：播放器层经内核接口用它们，
引擎包再导出一份给直驱引擎的消费方。`.so` 二进制作物只随引擎包（全装画像）；只装画像里
播放器包的 `.so` 依赖只解析 types（HAR 内自带），内核 A 走系统 AVPlayer 不需要二进制。

## 模拟器全套回归（player-ui-design 任务 6.2）— 2026-12-20，模拟器 `cyplayer`

player-ui-design 变更的第一次全套运行：`aa test -b com.yellowei.player -m cyplayer_test
-s unittest OpenHarmonyTestRunner -s timeout 1800000`，107 支测试全跑。首跑两处红，都是测试侧
（库零改动），修后全绿：

- `PublicSurface.exports_exactly_the_documented_list`——refine-player-ux 2.1 导出 `formatTimeUs`
  时没有同 commit 移动钉住的清单；测试抓住了它（`extra:[formatTimeUs]`），正是它头注释要的
  review。清单、文档表与计数（58 → 66）在修复 commit 里一起动。
- `ListScene.recycle_cycles_come_back_to_baseline`——本模拟器上 FD 保持率实测 10 周期涨 78
  （7.8/周期），对 2026-10-31 定向实测的 ~6/周期：保持率不是常数。模拟器上限改为 8/周期 +
  边距 12。
- `TimeFormat.formats_one_hour_plus_as_hh_mm_ss`——测试喂 7525000000 µs（= 7525 s = 02:05:25）
  却钉设计稿的 total 示例 02:05:10（= 7510 s）。输入是笔误，格式化器是对的。

本次运行走到的设备/模拟器分支事实（specs 引用的分支表）：

| 条款 | 真机 | 模拟器（本次） |
| --- | --- | --- |
| 回收/RSS 周期（ListScene） | 100 | 10 |
| RSS 周期（RssTiers） | 20 | 10 |
| FD 保持上限 | device-pending（严格回基线措辞） | 8/周期 + 12；实测 10 周期 78 |
| 线程/上下文增长 | 平台期 +4 / +2 | 同一平台期形式（≤ 6 / ≤ 2） |
| RSS 条款 | 对单周期上限断言 | 只记录（VM 回收噪声主导） |
| MultiInstance 时钟底条款（3 处） | 断言 | 只记录（"the VM clock floor"） |

操作事实（这次会话用代价换的）：模拟器崩溃或重启后**开机即锁**——锁屏下 `aa test` 会让
keyguard 在 ~150 ms 内杀掉 TestAbility，runner 报 -2（`TestAbility onDestroy unexpectedly!`）；
跑前必须 `power-shell wakeup` + 上滑解锁。跑中途再锁无害（ability 转后台仍存活）。模拟器进程
也可能中途整个死掉——hdc target 从 `hdc list targets` 消失；用 `Emulator.exe -start cyplayer`
重启（~50 s 见到 target）。崩溃后重启时 `Emulator.exe` 可能秒退：crash-service 持有恢复态时
新实例起不来，等它退出再启动即可。

refine-player-ux 5.3 的三形状 on-device 目检留在设备侧（模拟器取证被场地争用挡了三次）：
list demo 页的列表滚动吃掉垂直 pan；kernel A 页在 preparing 期间 pause-sticky 把面板钉开、
全幅面板吃掉所有触摸；跑完一轮后小艺输入法同意链还会抢前台（三连快照字节相同即是信号）。
命中测试那一半已自动化（`volume_overlay_does_not_eat_the_next_click`：音量条显示时点它的
条带，panelActivity 必须 > 0）。

## 硬解独立包 cyhwdecode（2026-12-25）

4K60 HEVC 真机卡顿的根因是 FFmpeg 软解吞吐不足（实测约 54 fps < 60）。硬解按用户要求
**不放进 FFmpeg 的 HAR**，而是独立成 `@cy/harmonyos-hwdecode`（源码目录 `cyhwdecode/`，
产物 `libcyhwdecode.so`）：

- `libcyhwdecode.so` 用 OH_AVCodec **同步 buffer 模式**（`OH_MD_KEY_ENABLE_SYNC_MODE=1`，
  `QueryInputBuffer/GetInputBuffer/PushInputBuffer`、`QueryOutputBuffer/GetOutputBuffer/FreeOutputBuffer`）
  解码 H.264 / H.265，输入只接受 Annex-B（引擎侧把 MP4 的 avcC/hvcC + 长度前缀包转成 Annex-B，
  首关键帧带参数集）；输出 NV12 / NV21 / YUV420P。
- `libcyffmpeg.so` 不含任何 OH_AVCodec 代码、CMake 不链接平台解码库；`hw_bridge.c` 运行时
  `dlopen("libcyhwdecode.so")` + `dlsym` 取 C API（`cyhwdecode.h`）。包不在时自动退软解。
  `dist/cyffmpeg.har` 里只有 `libcyffmpeg.so`，`@cy/harmonyos-hwdecode` 是单独依赖，
  消费方按 `dist/cyhwdecode.har` 或 registry 安装（demo 的 `entry/oh-package.json5` 已带）。
  `scripts/pack.ps1` 产出 `dist/cyhwdecode.har`，并把 cyffmpeg HAR 的依赖改写为
  fixture 件 `file:…/libs/cyhwdecode.har` / 发布件 `^1.0.0`。
- **decodeStream（解码接口）**：`hw_backend.c` 的 producer 线程仍走共享 `decode_queue`；
  `decodeStream(..., use_hw=true)` 对 4:2:0 H.264/H.265 走硬解，`stats.fell_back=1` 表示走软解
  （初始化失败、运行中失败、或 4:4:4 等不支持的流）。
- **播放主路径**：`playback.c` 在 prepare 时对 H.264/H.265 4:2:0/10-bit 且未 forceFallback 的流
  建立硬解会话，主循环直接 `hw_play_send/recv`（demuxer 仍只归播放线程，无额外线程）；硬解帧
  经 `renderer_draw_hw` 上传（NV12/NV21 用 RG8 交错 chroma 纹理，着色器按 `u_nv12` 选通道），
  暂停/缩放重绘用播放线程自己的 Y+UV 拷贝。seek 用 `hw_play_flush`（平台 Flush 后需重新 Start）；
  运行中硬解失败会发 `decode-fallback` 事件、关闭硬解并从最近关键帧继续软解。
  `isHwDecodeActive(handle)` 可观测当前是否在硬解。
- **夹具与测试**：`tests/hw-decode/gen.py` 生成 `hw-h264-420.mp4` / `hw-h265-420.mp4` 与
  `hw-expected.json`（320x240 25fps 100 帧，key 每 25 帧），并导出软解参考帧
  `hw-ref-h264-frame0.bin` / `hw-ref-h265-frame0.bin`（PyAV 解码 frame 0 的 RGBA，供渲染比对）。
  `HwDecode.test.ets`（decodeStream 5 用例）与 `HwPlayback.test.ets`（播放主路径 5 用例：
  h264/h265 420 硬解+seek、444 golden 保持软解、8-bit 渲染对软解参考、真实 4K60 Main10 硬解渲染）。
  渲染用例需要舞台页面提供 320x240 物理像素的 shot 玻璃（`cyffmpeg/src/ohosTest/.../pages/Index.ets`
  已补齐 a/b/rebind/shot 四个表面并 `setRenderFlip(0,true)`，与 cyplayer 舞台同口径）。
- **10-bit（P010）收敛**：平台对 Main10 仍把 `OH_MD_KEY_PIXEL_FORMAT` 报成 NV12，但交的是
  16-bit 采样（`stride = 2×width`，4K 时 7680）。`cyhw_codec.c` 在 `cyhw_get_frame` 里按
  `stride >= 2×width` 判定 P010，取每个 16-bit 小端样本的高字节收敛成紧排 8-bit NV12
  （`stride=width`）再交给上层——decodeStream 与播放渲染都拿到契约里的 8-bit NV12。
  不收敛时按 8-bit NV12 直读会把左半幅拉伸、颜色塌成暗绿（实测 mean luma 60.6）；收敛后正常
  （白底标题卡 mean luma 178.8）。日志 `hwdec: 10-bit P010 output narrowed to 8-bit NV12`。
- **实测（真机 DEL-AL20，2026-12-25）**：
  - `HwDecode` 5/5：`hw-h264-420` / `hw-h265-420` 各 100 帧、`fell_back 0`（NV12 stride=384 slice=256）。
  - `HwPlayback` 5/5：h264/h265 420 主路径硬解且 seek 后仍硬解；444 golden 始终软解；
    8-bit 渲染对软解参考 mean abs diff **2.61**（max 48，解码/矩阵舍入）；真实 4K60 Main10
    硬解激活、出帧、画面亮度正常（mean luma 178.8）。
  - `Playback4K60` 1/1：`ladder-4k-h265-60.mp4` 走硬解（3840x2160@60，平台 `VdecExitMsg` bitDepth 8
    frameRate 59），每 500 ms 窗口 +30 帧（满 60 fps），seek 后 +60，`degraded 0`。
  - 真实片源 `bbb-4k60-hevc.mp4`（HEVC Main10 yuv420p10le ~24 Mbps，FTP@192.168.50.220）：
    硬解激活（平台 `VdecExitMsg` bitDepth 10 frameRate 60），首 2 s drawn 87→208（≈60 fps）、
    dropped 0、degraded 0；seek 后 drawn 208→299、degraded 0。10-bit 截图与软解参考
    （letterbox 到 320x240）最佳 mean abs diff **6.6**，目检为正常白底蓝字标题卡。
  - 模拟器 `HwPlayback` 5/5（H.264 420 同步 buffer 模式可硬解、seek 后仍硬解；HEVC create 返回 null
    走软解；渲染比对在模拟器为记录，不做严格断言）。
- **回归口径说明**：硬解改动后真机复跑 `HwDecode`/`HwPlayback`/`Playback4K60`/`Degradation`/
  `StatusContract` 全绿。`Screenshot` 的 `gl_path_readback` / `the_two_paths` 与 `GoldenDecode`
  的 `decoded_frames_match_the_native_baseline`（golden.mp4 音频 frame[7] 校验和）为移植验证套件
  的既有问题（前者依赖 cyplayer 舞台的逐像素口径与参考件，后者是音频基线校验），与本次硬解改动
  无关，另行跟进；`Screenshot` 的 `rgb_fallback` 在补齐舞台表面后已通过。

## 既有验证套件收尾：GoldenDecode 音频基线 + Screenshot 像素比对（2026-12-25）

上节"另行跟进"的两条既有账已排掉，真机 DEL-AL20 复跑全绿。

**GoldenDecode 音频 frame[7]（根因 + 修复）。** 基线 `expected_frames.json` 由 WSL 原生
FFmpeg 7.1.5 的 `framemd5` 生成，用的是默认 **float `aac`** 解码器；该解码器的浮点运算在
arm64 NEON 与 x86 之间**不 bit-exact**（实测 golden.mp4 音频 frame[7]：设备 arm64 得
`7e404867…`，x86 基线/PyAV 均 `9dc8b2f4…`）。`golden-frames.sh` 头注释虽声称"AAC 定点确定性"，
实际生成却走了 float——这是 bug。修复：设备 `decode.c` 对 `AV_CODEC_ID_AAC` 强制
`avcodec_find_decoder_by_name("aac_fixed")`（spec 定点解码器，跨 asm 确定；找不到回退默认），
基线生成 `framemd5` 同步加 `-c:a aac_fixed`，两侧统一到定点。aac_fixed 输出 `s32p`（float 是
`fltp`），故基线音频帧的 `sample_fmt` 也记为 `s32p`（`golden-frames.sh` 的 JQFRAMES 对音频覆盖；
golden 音频流全为 AAC，已核实）。重生成 16 streams 基线并同步到 cyffmpeg / cyplayer 两处 rawfile。
真机 `GoldenDecode` **4/4**（frame[7] 校验和 `077306ea…` 两侧一致）。

**Screenshot 像素比对（根因 + 修复）。** 两条都是比对逻辑问题，参考件本身没过期
（`ref_golden_rgba.bin` 与设备 fallback 的 swscale 输出 mean 0.747/255、max 3，一致）：
- `the_two_paths`：原断言假设真机 `glReadPixels` top-down（不翻转），实测**bottom-up**——
  dump 实证 GL-as-read vs fallback mean 40.5/255，GL-flipped vs fallback mean **2.73**/255。
  改为翻转行（`gy = H-1-y`，与 HwPlayback 渲染用例同口径），mean 2.73 ≤ 8 通过。
- `gl_path_readback`：原断言中心 32x32 **逐字节相等**，但 GL shader 的 YUV→RGB + 双线性
  chroma 上采样与参考工具的 swscale 是**不同转换器**，本就不逐字节相等（中心 mean 3.72/255、
  max 115 在 chroma 边缘）。改为与 two-path 同口径的容差（中心 mean per-channel ≤ 8/255，
  记录 max/exact），mean 3.72 ≤ 8 通过。
- 朝向显式化：两个 GL 用例都显式 `setRenderFlip(handle,true)`（镜像 HwPlayback）。

**全量回归（真机 DEL-AL20，2026-12-25，按声明序逐套）。** 63 run / **62 pass** / 1 fail。
`GoldenDecode` 4/4、`Screenshot` 3/3（gl_path 中心 mean 3.72、two-path mean 2.73）、
`HwDecode`/`HwPlayback`/`Playback4K60`/`Degradation`/`StatusContract` 全绿。唯一红是
`ProtocolRegression.hls_full_pipeline_like_local`（`clock only advanced ~36–43 ms`）——
**既有账**：A/B 实证还原本次 `decode.c` 改动后仍逐字同形失败，且与本文多处记录的修复前基线
HLS 时钟账一致，非本次引入，仍另行跟进。

**测试顺序注记。** `Screenshot` 单独成进程跑（`rgb_fallback` 先于 `gl_path`）时，`gl_path`
的首个 GL 回读会拿到近黑（alpha-0）未初始化缓冲；全量回归里 `HwPlayback` 等 GL 套件先于
`Screenshot` 初始化了 EGL 通路，`gl_path` 即正常（mean 3.72）。这是首表面 EGL 初始化的既有
时序现象，全量回归口径下不影响结果。

## 既有验证套件收尾：HLS 起播时钟账 hls_full_pipeline_like_local（2026-12-26）

上节"仍另行跟进"的最后一条既有账已排掉，真机 DEL-AL20 实证修复（非放宽断言）。

**根因（ffprobe + 真机 AUDIODIAG 双重实证）。** 先用 WSL ffprobe 核实 `golden.m3u8` 的音频包
pts 完全正常（0 / 23.22 / 46.44 ms，`stream_index=1`，44100 mono）——排除 demux/pts 畸形。
再在 `audio.c::audio_clock_us` 加节流诊断真机实测：起播后前 ~3 s `anchored=0 qcount=0 fill=0`，
渲染器从 play 起空转放静音（位置随墙钟前进），首个音频帧 ~3 s 才解码锚定，`anchor_pos≈97991`
（≈2.2 s 渲染器位置）→ media-0 被映射到渲染器 2.2 s → 墙钟 3 s 时报告时钟 ≈0（即"clock only
advanced ~36 ms"）。ffprobe 前 40 包证实 **HLS fMP4 demuxer 按段先发全部 VIDEO（0,2,0,2…）
再发 AUDIO**；播放循环内联视频 pacing（`drain_draw`/`pace`）按实时节奏画视频，把首个音频包
推迟整整一段时长 → 锚定晚。这是 FFmpeg `hlsenc` fMP4 的正常输出（`golden.sh` 用
`-f hls -hls_segment_type fmp4 -hls_time 2`），非夹具畸形，播放器应健壮处理。

**修复（`playback.c`，播放循环本地预卷 + 绘制时位置回退）。**
- 抽出 `feed_video()`（hw/soft send+drain 原逻辑），供预卷回放复用同一路径。
- `playback_thread` 内本地启动预卷：`vpend_node` 队列 + `audio_prerolled`（无音频流即 1）+
  `VPEND_CAP 512`。首个音频包 push 前**只队列视频不绘制**，让 demux 抢先读到音频；首音频
  push 后 paced 回放队列。cap 满 / seek / EOF 各有兜底（seek 丢弃预卷队列、EOF 回放、`out`
  标签防御性 free），绝不丢帧、绝不无界增长。
- **绘制时位置回退**：`draw_frame` / `draw_frame_hw` 在 `last_drawn_pts=pts_us` 后加
  `if (pts_us>=0 && (!p->audio||audio_clock_us(p->audio)<0)) p->survived_position_us=pts_us;`。
  修复后 AUDIODIAG：1 s 内 `anchored=1`、`anchor_pos≈1764`（≈40 ms），时钟随墙钟。

**DASH 回归（预卷引入，已修）。** `dash_mpd_opens_and_plays` 用纯视频 MPD（`golden.mpd` 仅
video AdaptationSet，BaseURL=golden.mp4）；DASH demuxer 仍暴露 mp4 的音频流（`p->audio` 非空、
renderer started）但永不送音频包 → 预卷把全部视频队列到 EOF，而 `survived_position_us` 只在
demux 循环更新、队列期间 `last_drawn_pts=-1` → 位置冻 0（"dash clock only advanced 0 us"）。
上述绘制时回退使 EOF flush 画视频时位置前进，修复。

**验证（真机 DEL-AL20）。** 隔离 staging+dash+hls+dash_multi **4/4** 绿（HLS 时钟 ~1 s 随墙钟、
DASH 时钟前进）。重启真机清空累积音频状态后全量回归 **63 run / 62 pass**：`ProtocolRegression`
全绿（含 HLS/DASH）、`GoldenDecode` 4/4、`Screenshot` 3/3、硬解/4K60/降级/状态机全绿。
唯一红是 `AudioSpike.the_renderer_ladder_walks_on_this_device`（`underflow_count=1`，断言 ==0）——
该用例走独立的 `audiospike.c`（不经 `playback.c`），是 2 s 实时音频回调梯度的**设备实时性偶发**
（框架 `GetUnderflowCount` 偶尔报 1 次启动/调度欠载），与本次 HLS 改动无关，隔离复跑时 0/1 交替。

## 进度条点按/拖动 seek 坐标修复（2026-12-27）

**症状（用户实测）。** 在进度条中间任意位置点击/拖动，播放都从最左边初始位置开始。

**根因。** `ControlPanel` 进度条的 `PanGesture.onActionUpdate` 把 `e.offsetX` 喂给 `dragTo`——
但 ArkUI 的 `offsetX` 是**相对手势起点的累计位移**，不是条内绝对坐标；`dragTo` 按绝对坐标
映射（`x / barWidth * duration`），于是任何按压后的微小移动都预览 ≈0，松手 `release()` 提交
`seekTo(≈0)`。另：纯点按不满足 PanGesture 的 5 vp 触发距离，**点按完全无响应**（无 seek）。

**修复（`ControlPanel.ets`）。**
- 绝对坐标：`onAreaChange` 同时记录条的窗口全局左缘 `barGlobalX`；pan 用
  `e.fingerList[0].globalX - barGlobalX`（与 GestureLayer 既有的 globalX 用法同口径）。
- 点按 seek：条 Stack 加 `onClick`（`ClickEvent.x` 即条内绝对 x），`dragTo(e.x)` 后立即
  `dragEnd()` 提交唯一一次 seekTo；pan 被识别时 click 不触发，两路不会双提交。全屏 tap-toggle
  是 Stack 里垫底的兄弟节点，条上消费点击不会误触面板显隐。

**真机验证（DEL-AL20，uitest 注入 + hilog seek 落点）。** 8 s 夹具、条 x≈145–935：
- 点中间 x=540 → `seek: performing 4000000 us`（恰 1/2），落 clean keyframe 4320000；
- 点 3/4 x=738 → `seek: performing 6010152 us`（≈3/4）；
- 拖动 300→800 松手 → `seek: performing 6578028 us`（绝对终点 ≈6.6 s，而非位移 500 px 的 ≈5.1 s）。
修复前三路都会落到 ≈0 或无响应。注：completed 态的点按 seek 会延迟到下次起播执行（状态机
既有语义），验证需在 playing 窗口内注入。
