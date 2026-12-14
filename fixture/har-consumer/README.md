# har-consumer — the packaged-HAR fixture

An independent HarmonyOS project that consumes `@cy/harmonyos-ffmpeg-player` the way another
team would: **one dependency, the `.har` file, no source path into the player repo**.

```
entry/oh-package.json5   ->  "@cy/harmonyos-ffmpeg-player": "file:../libs/cyplayer.har"
```

`libs/cyplayer.har` is not tracked — it is copied from the player repo's build output
on every run, so the fixture always tests the artifact that was just produced.

## Build

```powershell
# in the player repo, first (this is what produces the artifact):
./scripts/build.ps1

# then here:
./scripts/build.ps1
```

The script copies the HAR into `libs/`, runs `ohpm install`, and builds the HAP. Signing
comes from `signing.local.json` (git-ignored, same shape as the player repo's).

> The bundle name is `com.yellowei.player` because this machine's debug profile is bound
> to that name and three device ids. Installing the fixture therefore replaces the demo
> build on the device — a property of the certificate, not of the SDK.

## What the page asserts

1. **local playback** — `golden.mp4` from rawfile, staged into `filesDir`
2. **network playback** — an `http://` source in the text field
3. **list scroll-back** — six items, play on enter / stop on leave, `cachedCount(1)`

For (2), serve the file with Range support:

```powershell
python scripts/range_server.py 8123 entry/src/main/resources/rawfile
```

then use `http://10.0.2.2:8123/golden.mp4` on the emulator
(`http://<host-lan-ip>:8123/golden.mp4` on a device).

## What this fixture already caught

- **`prepare()` on a dead host blocks the JS thread.** With DNS pointing
  `commondatastorage.googleapis.com` at 198.18.0.251, the open blocked for six seconds and
  the system killed the app (`THREAD_BLOCK_6S`). Network sources need a timeout or an
  off-thread prepare — tracked as an open item in the change.
- **An HTTP server without `Range` makes playback end in 1 ms.** `python -m http.server`
  answers 200 and ignores `Range`; the MP4's moov atom is at the end, the seek fails, and
  the player reports `completed` one millisecond after `playing`. `range_server.py` is
  the fix, and its header records why.
- **`onDisAppear` does not fire for scrolled-out `LazyForEach` items.** Five ENTERs, zero
  LEAVEs; the live set only grew. `onVisibleAreaChange([0.0, 1.0], ratio > 0)` is the
  signal that actually reports membership — with it the edges pair up and the live set
  stays at ~3.

- The bounded window is 2 s: a silent server now reports `network open timed out after 2000 ms` at +2.0 s and the app survives (`scripts/silent_server.py`). prepare() is still synchronous, so the UI stalls for those 2 s — the async open is tasks 6.3b.
