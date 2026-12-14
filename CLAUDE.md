# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repo is

CYPlayer (an iOS player) ported to HarmonyOS: a dual-kernel video player shipped as the HAR
`@cy/harmonyos-ffmpeg-player` plus a demo `entry` module. Work is driven by the OpenSpec change
`openspec/changes/port-cyplayer-to-harmonyos/` — `tasks.md` is the work ledger (checkboxes are
the progress record; one commit per task), `design.md` (D1–D13) is the design record, and
`docs/integration.md` is the measured-numbers doc the specs reference. The workflow loop is
`/opsx:apply`; finished changes go to `/opsx:archive`.

Project conventions: reply to the user in 中文; commit messages end with
`Co-Authored-By: Claude Code <noreply@anthropic.com>`; PR descriptions end with
`🤖 Generated with [Claude Code](https://claude.com/claude-code)`. The feasibility-first
mandate governs every "match the reference project" call: what works on HarmonyOS wins over
literal fidelity (e.g. FFmpeg version chosen for what the platform can build). SMB passwords
are the tester's to fill and must never be committed.

## Commands

Build (PowerShell, from repo root) — `scripts/build.ps1` is the CI entry and encodes the two
machine facts the build needs (DevEco's `jbr\bin` FIRST on PATH so bare `java` resolves;
`DEVECO_SDK_HOME` set; ohpm install before HAR deps resolve). On a machine where DevEco is
elsewhere, set `DEVECO_HOME` to its install dir.

```powershell
./scripts/build.ps1          # HAR + demo HAP
./scripts/build.ps1 test     # + the on-device test HAP
```

A HAR's test HAP is built with `genOnDeviceTestHap`, not `assembleHap` — for module
`cyplayer@ohosTest` (the script does this).

Run tests on device/emulator (hypium runner; single class via `-s class <ClassName>`):

```
hdc -t <target> shell "aa test -b com.yellowei.player -m cyplayer_test -s unittest OpenHarmonyTestRunner [-s class <Class>] -s timeout 300000"
```

Injection-heavy classes need `-s timeout 2400000` (~5 s per injected event). Always use
`hdc -t <serial>` — two targets (device + emulator) usually exist.

Third-party cross-compile: `third_party/build/build-all.sh <abi>` (WSL Linux-host OHOS clang
15.0.4, recipe in design D2; per-project scripts alongside it). The results are committed under
`third_party/prebuilt/<abi>/` — the native CMake hard-fails without them. `third_party/build/
golden*.sh` regenerate the `tests/golden/expected*.json` baselines (pitfalls recorded in those
scripts: ffprobe's `-show_entries stream=` double-counts HLS program streams; a field the
reference tool didn't report gets dropped, not defaulted).

## Architecture — the big picture

**Two kernels, one control shape.** Kernel B is the native FFmpeg core
(`cyplayer/src/main/cpp/`, plain C, cross-compiled static archives linked into the delivered
`.so`); kernel A is `AVPlayerCore.ets`, a thin adapter over the system AVPlayer. Both implement
the `PlayerKernel.ets` interface (same names, same shapes — the spec refuses the互换 promise;
they are NOT interchangeable). Kernel A is a capability subset: its protocol boundary is what
the system framework reaches (local/HTTP(S)/HLS); RTMP/RTSP/`smbp://` are kernel B only. The
panel gate (`MenuEntry.requires` + `MenuModel.setKernelCaps`) hides entries accordingly.

**ArkTS shell + native kernel + NAPI bridge** (design D1). The state machine lives in ArkTS
(D9); native opens/starts/pauses/stops and reports. Events cross via napi threadsafe functions.
The hot path stays native end to end — nothing crosses NAPI per frame.

**Multi-instance** (D10): a native registry `g_inst[8]` (`PLAYBACK_MAX_INSTANCES`), handles 1+
(0 = legacy default so pre-4.1 call shapes stay untouched); a full registry answers 0 — a clean
refusal. `bind(surface)/unbind()` implement the survival boundary: position/speed/volume/tracks
survive unbind; surface/context/buffers do not (unbind joins the loop, then tears down
audio/decoders/demux/surface).

**Render**: EGL/GLES YUV-texture path plus an RGB fallback (PixelMap). `setForceFallback` is a
test-only hook, not public API — the two-path agreement is a test concern.

**ABI-conditional behavior is deliberate** (the "Sonic precedent"): Sonic speed/pitch is
bypassed on the x86_64 emulator (`SONIC_BYPASS` in audio.c — heap corruption as linked there;
arm64 runs the shipping path). The EGL context version is ES2 on x86_64 / ES3 on arm64 (the
emulator passthrough drowns past ~1–2 contexts on a real ES3 version). The emulator has no
hardware decode path (both OH_AVCodec codecs fall back); hardware data paths are real-device
territory. Device-pending clauses are listed in `docs/integration.md`.

**The headers are the record.** `playback.h`, `audio.h`, `subtitles.h`, `decode.h` etc. carry
the measured mechanics written at the sites (thread ownership, field semantics, timing facts).
Read them; don't re-derive what they state.

## Testing

The test suite lives in the HAR's own test module (`cyplayer/src/ohosTest/`, hypium, ~85 tests
across 28 classes). uitest gesture injection runs through `executeShellCommand` (the typings'
fields are `exitCode`/`stdResult`); `shared/InjectionRecorder.ets` records events and knows
device vs emulator via `deviceInfo.productModel` (`onDevice()`). Golden fixtures in
`tests/golden/` are tracked as binary — a line-ending-normalized golden stops being a golden
(`.gitattributes` says so). Some tests branch on device vs emulator (100-cycle vs 10, top-down
vs bottom-up readback, tolerance vs byte-for-byte) — check the branch before trusting a number.

Instrument facts (measured, cost whole sessions to learn):
- The emulator instance is named `cyplayer` (`Emulator.exe -start cyplayer`); reboot with
  `hdc target boot` (plain `hdc reboot` is not a command).
- After a host reboot the emulator boots LOCKED — wake/unlock the screen before test runs or the
  keyguard kills the test app ~150 ms in and the runner reports -2.
- The full emulator suite needs host memory headroom (8+ GB free; it dies at startup under ~5).
- hilog masks non-public format args — use `%{public}x`; and `%{public}lld` prints literally on
  this system (use `%{public}d`).
- A feedback overlay must declare `HitTestMode.None` or it eats the click.

## Licenses

Package license MIT; `LICENSES/` + `THIRD_PARTY_LICENSES.md` track the static-link ledger
(FFmpeg LGPL-3 via mbedtls's --enable-version3; libsmb2 LGPL-2.1; sonic + mbedtls Apache-2.0;
zlib). The LGPL-3 static-link / Installation Information decision is a pre-publish call.
