# Proposal

## Why

The codec ladder (sdk-consumer 1.5, measured 2026-12-05 on the emulator) decoded
H.265 and VP9 at every rung but **drew zero frames for AV1** — and the reason is
harder than "slow": `third_party/prebuilt/arm64-v8a/lib/libavcodec.a` carries only
`ff_av1_decoder`, the hardware-acceleration wrapper, and no software decoder at
all.  AV1 is now the default for a large share of streaming-download and
screen-recording files, so a player that calls itself universal, and cannot open
an `av01` file even on a device with no AV1 hardware, has a hole in exactly the
case users bring from outside.

## What Changes

- Add **dav1d** (BSD-2-Clause, the fastest production AV1 software decoder) as a
  cross-compiled third-party component for `arm64-v8a` and `x86_64`, built with the
  same OHOS clang 15 chain as the rest of the stack, statically linked into the
  delivered `.so`.
- Rebuild FFmpeg with `--enable-libdav1d` so `avcodec_find_decoder(AV_CODEC_ID_AV1)`
  resolves to the dav1d decoder instead of the hwaccel-only wrapper.
- Turn the ladder's two AV1 rungs from "record only" into assertions, with the
  numbers the measurement produces as the record.
- Extend the third-party license ledger and `LICENSES/` with dav1d's BSD-2 text.

This is a dependency change, not a playback-architecture change: AV1 joins H.265
and VP9 on the existing software path, and the hardware path (probe, dispatch,
fallback event) is untouched.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `player-core-ffmpeg`: adds AV1 as a software-decoded codec — an `av01` source
  SHALL decode and render with the same state machine, counters and error
  reporting as the other software codecs.
- `build-and-package`: the cross-compile chain gains dav1d (meson/ninja build,
  both abis, static), and the license ledger gains its BSD-2-Clause entry.

## Impact

- `third_party/build/`: new `dav1d.sh` (fetch, meson cross-file, install into the
  per-abi prefix), `ffmpeg.sh` gains `--enable-libdav1d`, `paths.sh`/`build-all.sh`
  gain the component.
- `third_party/prebuilt/{arm64-v8a,x86_64}/`: `libdav1d.a`, headers, `dav1d.pc`.
- `cyplayer/src/main/cpp/CMakeLists.txt`: link `libdav1d.a` (FFmpeg's `.pc` pulls it,
  but the archive must be in the whole-archive set for the decoder registration to
  survive).
- `cyplayer/src/ohosTest/ets/test/CodecLadder.test.ets`: AV1 rungs asserted.
- `docs/integration.md`: the 1.5 section's AV1 conclusion is superseded by a link to
  this change; numbers for AV1 land here.
- Package size: dav1d is ~1.2 MB per abi stripped — the HAR grows by roughly that.
- Toolchain prerequisite: `meson` + `ninja` on the build host (neither is installed
  in WSL today; the build script SHALL fail loud with the install line when absent,
  not silently skip AV1).
