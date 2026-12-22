/*
 * Internal export surface — the probes and test hooks that used to sit on the public entry.
 *
 * `Index.ets` is the promise a consumer installs (openspec change `sdk-consumer`, D19: 导出面
 * 就是承诺面 — exporting a test hook is promising it).  The seven spike probes and the
 * force-fallback switch stay in the repository for the ohosTest suites and for on-device
 * diagnosis; they are reachable by relative path from inside this module, and they are
 * deliberately absent from the package's `main`.
 *
 * Nothing here is a compatibility promise.  When a probe's job is done, it leaves.
 */
import native from 'libcyffmpeg.so';

/* Mirrors the .d.ts — see the note at the top of Index.ets. */
export interface FrameInfo {
  n: number;
  pts_us: number;
  duration_us: number;
  key: number;
  pix_fmt: string;
  pict_type: string;
  width: number;
  height: number;
  sample_fmt: string;
  sample_rate: number;
  channels: number;
  channel_layout: string;
  nb_samples: number;
  checksum: string;
}

/* Mirrors the .d.ts — see the note at the top of Index.ets. */
export interface DecodeStats {
  window_min_us: number;
  window_max_us: number;
  peak_buffered_us: number;
  dropped_nonkey: number;
  shrank: number;
  fell_back: number;   /* mirrors the .d.ts — task 2.3's fallback event, reported once */
}

/* Mirrors the .d.ts — see the note at the top of Index.ets. */
export interface DecodeResult {
  stream_index: number;
  nb_frames: number;
  frames: FrameInfo[];
  stats: DecodeStats;
}

export function decodeStream(url: string, streamIndex: number, windowMinS: number,
                             windowMaxS: number, cap: number,
                             useHw?: boolean): DecodeResult {
  return native.decodeStream(url, streamIndex, windowMinS, windowMaxS, cap, useHw ?? false);
}

/* Mirrors the .d.ts — see the note at the top of Index.ets. */
export interface HwProbeStep {
  step: string;
  result: number;
}

/* Mirrors the .d.ts — see the note at the top of Index.ets. */
export interface HwProbeCodec {
  mime: string;
  steps: HwProbeStep[];
  failed_at: number;
}

/* Mirrors the .d.ts — see the note at the top of Index.ets. */
export interface HwProbeResult {
  avc: HwProbeCodec;
  hevc: HwProbeCodec;
  /* task 7.1 — AV1 and VP9 join the ladder (mime video/av01, video/vp9). */
  av1: HwProbeCodec;
  vp9: HwProbeCodec;
}

export function hwProbe(): HwProbeResult {
  return native.hwProbe();
}

/* Mirrors the .d.ts — see the note at the top of Index.ets. */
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
  gl_error_after_clear: number;   /* mirrors the .d.ts — GLenum, 0 = GL_NO_ERROR */
  viewport_str: string;           /* expect "0,0,64,64" on a live context */
  note: string;
}

export function renderProbe(): RenderProbeResult {
  return native.renderProbe();
}

/* Mirrors the .d.ts — see the note at the top of Index.ets.  Takes ~2 s. */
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

export function audioSpike(): AudioSpikeResult {
  return native.audioSpike();
}

/* Mirrors the .d.ts — task 6.2's test hook (test-only; the .d.ts note says why). */
export function setForceFallback(handle: number, on: boolean): void {
  native.setForceFallback(handle, on);
}

/* Task 2.8's ffmpeg command-line entry (D7), moved here 2026-12-05 by the sdk-consumer review:
 * arbitrary argv is not a promise a HAR can keep — it can read and write files, run any filter,
 * and no consumer-facing test can cover the space.  The ohosTest suites (FfMain.test.ets) keep
 * calling it through this file; a consumer that wants a custom pass asks for a named API. */
export function ffmpegCommand(args: string[]): Promise<number> {
  return native.ffmpegCommand(args);
}

/* player-ui-polish 1.4: the icon convention's PURE half for the ohosTest suite (StyleIcon.test).
 * The renderer component itself stays internal to src/main/ets; only the branch function and
 * the key→resource mapping cross this line, and neither is a consumer promise. */
export { useBuiltinIcon, iconResource } from './src/main/ets/StyleIcon';
