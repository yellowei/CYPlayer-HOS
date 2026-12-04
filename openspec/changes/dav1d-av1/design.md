# Design

## Context

See `proposal.md` — Why.  What matters for the approach:

- The delivered `.so` is assembled from per-abi static archives under
  `third_party/prebuilt/<abi>/`, all built by `third_party/build/*.sh` with the Linux
  OHOS clang 15 in WSL (`paths.sh`).  FFmpeg's `configure` finds the other third-party
  libraries through `$OUT/lib/pkgconfig`, which is the only pkg-config path it sees.
- The measurement that prompted this change (sdk-consumer 1.5): the prebuilt
  `libavcodec.a` has only `ff_av1_decoder` (the OH_AVCodec hwaccel wrapper); there is no
  software AV1 decoder in the archive, so AV1 draws zero frames even on the emulator.
- The build host (WSL) has **no meson, no ninja, no pip, no sudo**.  dav1d builds only
  with meson.

## Goals / Non-Goals

Goals:

- `av01` sources decode through dav1d on both abis, on the same software path as
  H.265/VP9 (state machine, counters, buffering, seek, recycle).
- One-command reproducible build: `build-all.sh <abi>` builds dav1d before FFmpeg, and
  a missing meson/ninja fails loud with the install line.
- License ledger and shipped texts updated (BSD-2-Clause).

Non-Goals:

- AV1 **hardware** decoding (that is sdk-consumer 7.1's `hwProbe` extension; this
  change only guarantees a software floor).
- AV1 encoding, dav1d's CLI tools or tests (not shipped, not built).
- Replacing libaom's *encoder* anywhere: nothing in this project encodes.

## Decisions

### D1 — dav1d, not libaom, not "FFmpeg native"

FFmpeg has no native AV1 decoder of its own (the `av1` decoder is the hwaccel
dispatcher we already ship).  Between the two real software decoders: libaom's decoder
is the reference implementation but roughly 2–3× slower than dav1d and much larger;
dav1d is BSD-2-Clause (compatible with this package's MIT + LGPL-3 posture, and one
more permissive component does not change the LGPL analysis), is the decoder FFmpeg's
own CI prefers, and has hand-written NEON/AVX2.  Pin **dav1d 1.5.4**.

### D2 — static archive inside the delivered `.so`, like every other dependency

Same shape as mbedtls/libsmb2: `libdav1d.a` links into `libcyplayer_native.so`, hidden
by the `--exclude-libs,ALL` from sdk-consumer 2.1 (so dav1d's ~200 `dav1d_*` symbols
never reach a host's dynamic scope).  A separate `.so` would need its own packaging,
SONAME and load-order story in the HAR for zero benefit.

Bitdepth: build dav1d's default (8-bit **and** 16-bit paths).  10-bit AV1 is common in
HDR sources; the 16-bit path costs size, not correctness, and the decoder picks per
stream.

### D3 — meson/ninja without root

The build script checks both tools and, if missing, prints exactly two no-root
commands (meson from its release tarball run as `python3 meson.py`, ninja's static
`ninja-linux.zip` binary) and exits non-zero — it must not quietly produce a package
without AV1 (spec: 构建机缺 dav1d 的构建工具).  Tools land in `$TOOLS/bin`, which the
scripts already put on `PATH`.

### D4 — dav1d first in build order; FFmpeg learns it through pkg-config

`build-all.sh` builds dav1d before FFmpeg; `dav1d.pc` installs into
`$OUT/lib/pkgconfig`, which is already `PKG_CONFIG_PATH`, so `ffmpeg.sh` only gains
`--enable-libdav1d`.  The FFmpeg configure banner must show `libdav1d` in "External
libraries" and `CONFIG_LIBDAV1D=1`; if configure cannot find it, the build fails there
rather than silently shipping the hwaccel-only wrapper again.

### D5 — CMake: `libdav1d.a` joins `DEP_LIBS` (plain, not whole-archive)

`ff_libdav1d_decoder` lives in the already whole-archived `libavcodec.a` and references
`dav1d_*`; a plain archive in `DEP_LIBS` is pulled by that reference.  Whole-archiving
it would only add dead code and risk duplicate symbols.

### D6 — verification climbs the same ladder

`CodecLadder`'s AV1 rungs stop being "record only": 1080p asserts `drawn ≥ 90/96`, 4K
asserts `drawn > 0` with the number recorded (the emulator is an x86_64 VM without AVX
guarantees and without nasm for dav1d's x86 asm — its 4K number is not a product
claim).  The device run (DEL-AL20) tightens both.  A second, independent check:
`ffmpeg -decoders` through the FfMain path must list an `av1` decoder with
`libdav1d` in its name.

## Risks / Trade-offs

- **[dav1d's x86_64 asm needs nasm, absent here]** → build x86_64 with
  `-Denable_asm=false` and say so in the script; aarch64 asm is compiler-only and stays.
  Consequence: emulator AV1 numbers are a floor, not representative — already the rule
  for every emulator number in this project.
- **[FFmpeg configure silently keeps the hwaccel wrapper if dav1d.pc is not found]** →
  the script greps `CONFIG_LIBDAV1D` in the produced `config.h` and fails the build if
  it is not 1.
- **[Package size grows ~1.2 MB per abi]** → accepted; measured and recorded in the
  HAR-size line of the integration doc.
- **[dav1d thread pool interacts with our own decode loop]** → dav1d defaults to
  frame-threading with N threads; FFmpeg's wrapper caps threads by
  `avctx->thread_count`.  We keep the existing `thread_count` policy; the ladder checks
  frame counts, and the concurrency suite checks two instances at once.
- **[10-bit path regressions on older devices]** → the 16-bit path is pure C on every
  abi; correctness is checked by a 10-bit fixture in the ladder (added by this change).

## Migration Plan

1. Build dav1d for both abis into `third_party/prebuilt/`.
2. Rebuild FFmpeg with `--enable-libdav1d`; verify `CONFIG_LIBDAV1D` and
   `ff_libdav1d_decoder` in `libavcodec.a`.
3. Relink the `.so`; run `CodecLadder` (AV1 rungs asserted), `FfMain` (`-decoders`),
   and the sdk-consumer regression set on the emulator.
4. Device run on DEL-AL20 when it is online; tighten the 4K AV1 threshold then.

Rollback: revert the commit and rebuild the prebuilt tree — dav1d is additive, no
existing decoder path is modified.

## Open Questions

- Whether 4K AV1 holds realtime on DEL-AL20 (the emulator number will be a floor).
- Whether the 16-bit path is worth its ~300 KB per abi on the smallest target device;
  keep it unless a size budget says otherwise.
