/*
 * ArkTS-visible shape of libcyffmpeg.so.
 *
 * This file is the contract the ArkTS side compiles against; the C side is
 * cyplayer_napi.c.  They are kept in the same commit on purpose — a drift here is a
 * runtime undefined, not a compile error.
 */

export interface DepsReport {
  ffmpeg: string;
  mbedtls: string;
  zlib: string;
  sonic: string;
}

export interface SmbProbeResult {
  size: number;
  head: string;
}

/* One enumerated stream.  The field names are the C struct's fields verbatim — see
 * cyplayer/src/main/cpp/demux.h — and the golden baseline in tests/golden/expected.json is
 * written with these same names so the ArkTS comparison is field-for-field.  A mapping layer
 * between the two is where a test starts agreeing with itself. */
export interface StreamInfo {
  index: number;
  codec_type: string;
  codec_name: string;
  profile: string;
  width: number;
  height: number;
  pix_fmt: string;
  sample_rate: number;
  channels: number;
  channel_layout: string;
  duration_us: number;   /* -1 when the container does not report it */
  nb_frames: number;
  language: string;
}

export interface ProbeResult {
  container: string;
  duration_us: number;
  nb_streams: number;
  streams: StreamInfo[];
}

export function avVersion(): string;

export function depsReport(): DepsReport;

export function smbProbe(server: string, share: string, path: string,
                         user?: string, password?: string, domain?: string): SmbProbeResult;

/* One decoded frame, in DECODE order — the order the decoder emits, which is what both sides
 * produce (the baseline says decode order so nobody has to remember that for these files the
 * two orders coincide).  Field names are decode.h's and the baseline's, verbatim.
 *
 * Everything here is present on the wire — the bridge sends every field on every frame.  The
 * BASELINE is the side that omits some: it drops anything the reference tool did not report
 * (ffprobe's audio frame record has no sample_rate; the AAC priming frame has no duration),
 * because a baseline that fabricates a value asserts a thing the reference never said.  So the
 * test walks the baseline's keys and compares those, and a key the baseline lacks is not
 * asserted.  See tests/golden/expected_frames.json and third_party/build/golden-frames.sh. */
export interface FrameInfo {
  n: number;
  pts_us: number;          /* -1 when the decoder did not know it */
  duration_us: number;     /* 0 when the frame carries none — the priming frame does */
  key: number;             /* 1 = key frame; the window policy may only drop the others */
  pix_fmt: string;
  pict_type: string;
  width: number;
  height: number;
  sample_fmt: string;
  sample_rate: number;
  channels: number;
  channel_layout: string;
  nb_samples: number;
  checksum: string;        /* audio only: MD5 over the samples as s16; empty for video */
}

export interface DecodeStats {
  window_min_us: number;     /* the lower bound, as configured — the rule never moves it */
  window_max_us: number;     /* the EFFECTIVE ceiling, after the max < min rule */
  peak_buffered_us: number;
  dropped_nonkey: number;    /* frames the window policy dropped */
  shrank: number;            /* 1 if the policy fired at all */
  fell_back: number;         /* task 2.3: 1 when hardware was asked, init failed, and this run ran on software */
}

export interface DecodeResult {
  stream_index: number;
  nb_frames: number;
  frames: FrameInfo[];
  stats: DecodeStats;
}

export function probeStreams(url: string): ProbeResult;

/* windowMinS / windowMaxS in SECONDS — the unit the spec's 动态缓冲窗口控制 uses.  0/0 means no
 * ceiling, which is what the baseline-matching run passes so the frame sequence is the
 * decoder's own. */
export function decodeStream(url: string, streamIndex: number, windowMinS: number,
                             windowMaxS: number, cap: number,
                             useHw?: boolean): DecodeResult;

/* Task 2.3's spike — the OH_AVCodec init ladder run on THIS device, one entry per step
 * (create, setcallback, configure, prepare, start).  result is the call's OH_AVErrCode
 * (AV_ERR_OK = 0); create's is 0 or -1, because CreateByMime answers NULL, not an error code.
 * failed_at is the first non-zero step, or -1 if the whole ladder passed.  See
 * cyplayer/src/main/cpp/hwprobe.h for the question this answers. */
export interface HwProbeStep {
  step: string;
  result: number;
}

export interface HwProbeCodec {
  mime: string;
  steps: HwProbeStep[];
  failed_at: number;
}

export interface HwProbeResult {
  avc: HwProbeCodec;
  hevc: HwProbeCodec;
  /* task 7.1 — the two encodings the SDK exposes decoders for from API 23 (mime video/av01 and
   * video/vp9).  A "no decoder here" answer is failed_at 0 at create. */
  av1: HwProbeCodec;
  vp9: HwProbeCodec;
}

export function hwProbe(): HwProbeResult;

/* Task 2.4's spike — the EGL/GLES chain run on THIS device, dlopen-first (see
 * cyplayer/src/main/cpp/renderprobe.h for the question).  The dlopen_* fields are the link-time
 * question answered at runtime; the rest walks eglInitialize -> chooseConfig -> pbuffer ->
 * context -> glGetString -> clear -> readPixels, and clear_readback_ok is the answer that
 * matters: a stack that loads and rasterizes answers 1, one that loads and lies answers 0. */
export interface RenderProbeResult {
  dlopen_egl: number;
  dlopen_gles2: number;
  dlopen_nativewindow: number;
  egl_initialize: number;
  egl_major: number;
  egl_minor: number;
  choose_config: number;
  pbuffer: number;
  context: number;
  gl_version: string;
  gl_vendor: string;
  gl_renderer: string;
  clear_readback_ok: number;
  gl_error_after_clear: number;   /* GLenum; 0 = GL_NO_ERROR */
  viewport_str: string;           /* expect "0,0,64,64" on a live context */
  note: string;
}

export function renderProbe(): RenderProbeResult;

/* Task 2.6's spike — the ohaudio renderer ladder run on THIS device (see
 * cyplayer/src/main/cpp/audiospike.h for the question).  Every step field is the
 * AUDIOSTREAM_Result code it returned (0 = AUDIOSTREAM_SUCCESS); callbacks_seen is how many
 * times the audio framework asked for data during the 2 s window, frame_position/
 * timestamp_ns are the hardware clock reading the sync measurement will rest on, and
 * underflow_count is the real-time answer.  Takes ~2 s — runs on the caller's thread. */
export interface AudioSpikeResult {
  builder_create: number;
  set_sampling_rate: number;
  set_channel_count: number;
  set_sample_format: number;
  set_encoding_type: number;
  set_frame_size: number;
  set_write_callback: number;
  set_renderer_info: number;
  generate_renderer: number;
  start: number;
  callbacks_seen: number;
  get_timestamp: number;
  frame_position: number;
  timestamp_ns: number;
  underflow_count: number;
  stop: number;
  release: number;
  note: string;
}

export function audioSpike(): AudioSpikeResult;

/* Task 2.4's surface binding and playback controls — the demo page's buttons.  These throw on
 * failure (the file's existing convention); playVideo returns once the pipeline is up and the
 * playback thread runs on.  mode is the HAR's exported RENDER_MODE_* constants — the same three
 * as render_gles.h's.  registerXComponent takes the surfaceId string from
 * getXComponentSurfaceId() plus the px size from getXComponentSurfaceRect() — the typings have
 * no native-handle getter, so the size comes from the ArkTS side. */
export function registerXComponent(surfaceId: string, width: number, height: number): void;
export function playVideo(url: string, streamIndex: number, mode: number): void;
export function setMode(mode: number): void;
/* Task 4.4 (D-ux7): the per-instance mode verb — setModeH scopes the change to the instance's
 * own handle (the field survives unbind, the same list as speed/volume; bind re-feeds the
 * renderer).  modeH answers the instance's current mode (-1 = no such instance) — the host reads
 * it (the demo's aspect entry marks the current selection with it). */
export function setModeH(handle: number, mode: number): void;
export function modeH(handle: number): number;
export function stopVideo(): void;

/* Task 2.5's RGB fallback bridge: the callback runs on the JS thread once per frame whose format
 * cannot take the YUV main path (the frame arrives as RGBA, stride in bytes per row).  The
 * ArkTS side builds a PixelMap per frame and shows it via an Image component (D4).  The buffer
 * is only valid during the call — copy what you keep. */
export function setRgbFallbackCallback(cb: (buffer: ArrayBuffer, width: number, height: number,
                                            stride: number, instance: number) => void): void;

/* Task 2.6: speed in [0.5, 2.0] — Sonic's speed/pitch pair on the audio path (pitch is the
 * compensation multiplier that keeps the tone), pace division on the video-only path.
 * Throws on out-of-range.  Safe during playback. */
export function setSpeed(rate: number): void;

/* Task 2.6: the two clocks, microseconds — audio = what the hardware is playing
 * (GetTimestamp mapped through the speed), video = pts of the last frame handed to the
 * screen.  -1 = not running / no such path.  The 10-minute 2x sync run samples these. */
export interface ClocksResult {
  audio_us: number;
  video_us: number;
}

export function clocks(): ClocksResult;

/* Task 3.1's panel status — the progress bar's three numbers, microseconds; what each one
 * honestly is is stated in cyplayer/src/main/cpp/playback.h (position = the audio clock when
 * an audio path exists, else the video clock; buffered = position + the ring's hold — on this
 * path the ring IS the buffer; duration = the container's).  -1 = not running / not reported. */
export interface PlaybackStatus {
  position_us: number;
  buffered_us: number;
  duration_us: number;
  /* fix-4k-hevc-playback D2: the sync counters, same values statusH reports for handle 0 —
   * "playing with zero frames" must be visible through the public status, not only the
   * per-instance route.  -1 = no instance / not reported.  (Kept in step with cyffmpeg's
   * types/libcyffmpeg/Index.d.ts — the two copies are one contract.) */
  frames_drawn: number;
  frames_dropped: number;
}

export function playbackStatus(): PlaybackStatus;

/* Task 3.2's gesture verbs — fire-and-forget; the semantics (and which thread performs the
 * seek) are cyplayer/src/main/cpp/playback.h's.  The panel sees the result through
 * playbackStatus, which is also why these return nothing. */
export function seekTo(targetUs: number): void;

export function setVolume(vol: number): void;   /* [0, 1] */

/* Task 3.3's audio-track switch — the avformat index of an audio stream in the CURRENT
 * container.  Fire-and-forget; the thread rules and the renderer-format constraint (tracks
 * must share the first track's rate/channels) are playback.h's / audio.h's.  The data-driven
 * panel's track entries drive this — the host's callbacks, not panel constants. */
export function selectAudioTrack(streamIndex: number): void;

/* Task 2.7: the lifecycle split — prepare opens (nothing flows), play starts the flow,
 * pause/resume freeze and unfreeze, stop tears down (the instance is ready to prepare
 * anew).  prepare/play THROW with the reason — the ArkTS state machine catches and takes
 * the error edge with it.  Single instance until 4.1 (the bind/unbind decoupling). */
/* Task 5.3: credentials and protocol switches can be supplied WITHOUT putting them in the URL.
 * Everything optional; omitting it is the old behaviour (URL userinfo only).  The password is
 * never echoed back: native redacts it out of every log line, and the ArkTS side exposes
 * redactUrl() for whatever a host chooses to display. */
export interface MediaOptions {
  user?: string;        /* userinfo to inject in front of the host; replaces any in the URL */
  password?: string;    /* free of @ / ? # and spaces — those cannot ride a URL (throws if not) */
  verifyHost?: boolean; /* sftp only: check the host key against known_hosts before credentials */
  knownHosts?: string;  /* sftp + verifyHost: the file to check against */
}
export function prepare(url: string, streamIndex?: number, options?: MediaOptions): void;
export function play(): void;
export function pause(): void;
export function resume(): void;

/* Task 2.7's event bridge (D7): one callback for native-reported events — 'completed'
 * fires at EOF after the drain.  The callback runs on the JS thread via a threadsafe
 * function; the settings callback thread contract (settings-api) documents that this is
 * where callbacks land on HarmonyOS. */
export interface PlayerEvent {
  type: string;      /* 'completed'; 'buffering'/'buffered' (task 3.5); 'subtitle'/
                      * 'subtitle-clear' (task 3.6); the hw-fallback event joins when the switch lands */
  code: number;
  message: string;
  start_us: number;  /* task 3.6: the subtitle display window, absolute media-time µs —
                      * the house unit; 0/0 on the older event types */
  end_us: number;
  instance: number;  /* task 4.1 (D10): which instance the event belongs to — 0 = the legacy
                      * default; the ArkTS side routes PlayerCore instances by this */
}

/* Task 4.1 (D10): the instance registry + the surface lifecycle.  createInstance returns the
 * handle (0 when the registry is full); bindSurface attaches the instance's renderer to a LIVE
 * XComponent surface (throw with the reason on failure); unbind releases the render context
 * and the surface reference.  The survival boundary is the spec's (list-playback): position/
 * speed/volume/tracks stay on the instance; surface/context/buffers rebuild on re-bind. */
export function createInstance(): number;
export function rendererCount(): number;   /* task 4.1: live render contexts — the baseline counter */
export function bindSurface(handle: number, surfaceId: string, width: number, height: number): void;
export function unbind(handle: number): void;
/* Surface resize (fullscreen / rotation / window resize, 2026-12-22): the XComponent's pixel
 * size changed while the handle is bound — the renderer refits its viewport and aspect math
 * (without it a resized window kept the old-size picture).  handle 0 = the legacy default
 * (the registerXComponent slot).  Throws when no renderer is attached for the handle. */
export function resizeSurface(handle: number, width: number, height: number): void;

/* Task 4.1: the per-instance lifecycle + the survival-boundary verbs (playback.h states the
 * thread rules; the state machine stays ArkTS-side — D9).  prepare/play throw with the reason
 * like their legacy twins.  statusH answers the same shape as playbackStatus. */
export function prepareH(handle: number, url: string, streamIndex?: number, options?: MediaOptions): void;

/* Task 6.3b: the open off the JS thread.  Returns as soon as the work is STARTED; the open
 * answers through the event bridge as 'prepared' (code 0) or 'error' (code -1, message = the
 * reason), both carrying this handle.  Throws only when it cannot start (no such instance, an
 * open already in flight).  While one is in flight, stop()/unbind() set a cancel and return;
 * the answer comes as an 'error' with "open cancelled by the caller".  isPreparing answers the
 * flag for tests; cancelPrepare is what stop() uses underneath. */
export function prepareAsync(url: string, streamIndex?: number, options?: MediaOptions): void;
export function prepareAsyncH(handle: number, url: string, streamIndex?: number, options?: MediaOptions): void;
export function cancelPrepare(handle: number): void;
export function isPreparing(handle: number): boolean;
export function playH(handle: number): void;
export function pauseH(handle: number): void;
export function resumeH(handle: number): void;
export function stopH(handle: number): void;
export function destroyInstance(handle: number): void;
export function setSpeedH(handle: number, rate: number): void;
export function setVolumeH(handle: number, vol: number): void;
export function seekH(handle: number, targetUs: number): void;
export function selectAudioTrackH(handle: number, streamIndex: number): void;
export function selectSubtitleTrackH(handle: number, streamIndex: number): void;
export interface InstanceStatus {
  position_us: number;
  buffered_us: number;
  duration_us: number;
  /* Task 4.4: the per-instance sync counters — the loop's two outcomes (the spec's
   * 无静默丢帧 criterion: drops must be visible). */
  frames_drawn: number;
  frames_dropped: number;
}
export function statusH(handle: number): InstanceStatus;

/* Task 3.6: the subtitle track switch (specs 字幕轨) — the avformat index of a SUBTITLE
 * stream, or -2 for off.  The request pattern (playback.h): JS sets, the playback loop
 * performs; 'subtitle-clear' fires as the switch lands, then events come from the new track. */
export function selectSubtitleTrack(streamIndex: number): void;

export function setEventCallback(cb: (event: PlayerEvent) => void): void;

/* Task 2.8: the ffmpeg command-line entry (design D7, specs/protocol-support).  args is
 * the FULL argv, program name included — the source project's convention:
 * ['ffmpeg', '-ss', '00:00:02', '-i', in, '-f', 'image2', '-y', out.png].
 *
 * Resolves with the CLI's exit code (0 = success); rejects only on our own failures (bad
 * args).  D7's task queue made literal: the call runs as async work on a worker thread,
 * which is what makes two ArkTS calls able to overlap at all — and the library's internal
 * mutex (ffmain.c) serializes the actual ffmpeg_main runs there, so callers never lock
 * anything themselves (the source project hands its global lock to the caller; that
 * convention is what D7 retires).
 *
 * Sharp edge inherited from fftools: a command that fails HARD can take the process down
 * with it (the signal handler's >3-signals path calls exit).  Valid commands return their
 * code cleanly.  See cyplayer/src/main/cpp/ffmain.h. */
export function ffmpegCommand(args: string[]): Promise<number>;

/* Task 5.5 (spec render-pipeline 截图): the current frame as image data — both render paths
 * answer (the spec's 两种渲染路径下结果一致).  The live path answers: the GL path a
 * glReadPixels of the displayed frame (the loop thread, the request pattern), the RGB
 * fallback path the last frame its sink delivered.  Rows are as the path produced them (GL
 * readback is bottom-up; the fallback is top-down) — the flip is the UI layer's.  handle
 * omitted/0 = the default instance.  Rejects with the reason when nothing is playing.
 * ASYNC (task 5.5, measured 2026-11-02): a paused instance answers through the loop's request
 * pattern — the loop must WAKE to answer, so the poll lives on a worker thread and the JS
 * thread stays free to drive the resume between the request and the answer. */
export interface ScreenshotResult {
  buffer: ArrayBuffer;   /* RGBA, stride bytes per row */
  width: number;
  height: number;
  stride: number;
}
export function screenshot(handle?: number): Promise<ScreenshotResult>;

/* Task 6.2 TEST HOOK (not public API — the spec promises the fallback on frame FORMAT, not a
 * force switch): route even yuv420p through the RGB fallback, so one fixture can be answered by
 * BOTH render paths and the 一致 requirement is checked directly on one frame.  The Screenshot
 * test's device branch uses it (renderProbe/hwProbe are the same test-surface precedent). */
export function setForceFallback(handle: number, on: boolean): void;

/* fix-4k-hevc-playback 3.2 TEST HOOK (not public API — the setForceFallback precedent): cap
 * the NEXT video open's frame threads (0 = policy default), so the D3 degraded path stays
 * reproducible after the D1 thread fix.  Set while idle; thread_count is an open-time option.
 * (Kept in step with cyffmpeg's types copy — one contract.) */
export function setVideoThreadLimitForTest(limit: number): void;

/* TEST HOOK (not public API, the setVideoThreadLimitForTest precedent): the audio renderer's
 * actual volume, [0,1] (-1 = no audio path).  Read-only read-back of OH_AudioRenderer_GetVolume,
 * so a renderer that starts at 0.0 (silent) is machine-checkable. */
export function audioVolumeForTest(handle: number): number;

/* fix-4k-hevc-playback D3: true while the instance is in sustained-lag degradation (skip_frame
 * shed).  Read-only observability beside the additive 'degraded'/'recovered' events. */
export function isDegraded(handle: number): boolean;

/* fix-4k-hevc-playback: true while the instance decodes video through the hardware decoder
 * (libcyhwdecode, dlopen'd from @cy/harmonyos-hwdecode); false on software (package absent,
 * ineligible stream, or after a runtime decode-fallback).  Read-only observability.
 * (Kept in step with cyffmpeg's types copy — one contract.) */
export function isHwDecodeActive(handle: number): boolean;

/** hwdecode-availability: true when the optional @cy/harmonyos-hwdecode module
 *  (libcyhwdecode.so) is bundled AND the device exposes a hardware video decoder; false when
 *  the module was not imported or the device has no hardware decode.  The player's built-in
 *  decode button reads this: usable when true, greyed out when false. */
export function isHwDecodeAvailable(): boolean;

/** hwdecode-status: 0 = usable; 1 = hwdecode module not bundled (hint 未引入硬解SDK);
 *  2 = module bundled but the device has no hardware decode (hint 当前设备不支持硬解). */
export function hwDecodeStatus(): number;

/* The hardwareDecode preference (the settings-api switch, D6): on=true asks for the hardware
 * main path (the shipped default — eligible H.264/H.265 4:2:0 streams take libcyhwdecode),
 * on=false forces software even for eligible streams.  PREPARE-TIME: the hardware session is
 * created at prepare, so a change lands on the NEXT prepare (re-open the source to apply).
 * handle 0 = the legacy default; the choice survives its per-open re-alloc. */
export function setHwDecodeH(handle: number, on: boolean): void;

/* The V-flip switch (not public API — a platform fact, not a feature): 1 mirrors the quad's V
 * axis for GL stacks that keep textbook GL semantics, where the authored quad shows the picture
 * upside down.  Measured 2026-12-02 on the emulator; the DEL-AL20 keeps the authored shape.
 * Remembered per instance, so calling it before bind still lands.  Default 0. */
export function setRenderFlip(handle: number, on: boolean): void;

/* Task 2.9: the subtitle decode + parse layer (specs/player-core-ffmpeg 字幕轨).  The thing
 * under test is subtitles.c; this marshals — the same arrangement as probeStreams/decodeStream.
 * startUs is optional: 0/omitted decodes from the top; a value seeks there first (the
 * seek-alignment path — subtitles.h states the measured behavior it matches).  Times are
 * ABSOLUTE media time in microseconds — the +23 ms the reference measures on the golden is part
 * of the baseline, not a rounding error.  text is the parsed string with ASS style override
 * codes stripped and \N rendered as a newline. */
export interface SubtitleEvent {
  start_us: number;
  end_us: number;
  text: string;
}

export interface SubtitleTrack {
  stream_index: number;
  language: string;
  nb_events: number;
  events: SubtitleEvent[];
}

export function subtitleEvents(url: string, streamIndex: number,
                               startUs?: number): SubtitleTrack;
