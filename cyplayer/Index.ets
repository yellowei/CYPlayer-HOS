/*
 * Public export surface for the cyplayer HAR.
 *
 * The scaffold export is what task 1.3's demo uses to prove HAR import works.  The three
 * functions below are task 1.2's spike surface — thin pass-throughs, deliberately, so the
 * ArkTS shape stays the thing under test and not a wrapper.
 *
 * The interfaces here mirror src/main/cpp/types/libcyplayer_native/Index.d.ts by hand.
 * That duplication is on purpose: it keeps the published ArkTS API independent of the
 * .so's internal shape.  They are structurally identical, so the compiler accepts the
 * assignment; if they ever diverge it is a compile error, not a runtime undefined.
 */
import native from 'libcyplayer_native.so';

export const CYPLAYER_SCAFFOLD: boolean = true;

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

/* Mirrors the .d.ts — see the note at the top of the file. */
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

export function avVersion(): string {
  return native.avVersion();
}

export function depsReport(): DepsReport {
  return native.depsReport();
}

export function smbProbe(server: string, share: string, path: string,
                         user?: string, password?: string, domain?: string): SmbProbeResult {
  return native.smbProbe(server, share, path, user, password, domain);
}

export function probeStreams(url: string): ProbeResult {
  return native.probeStreams(url);
}

/* Mirrors the .d.ts — see the note at the top of the file. */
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

/* Mirrors the .d.ts — see the note at the top of the file. */
export interface DecodeStats {
  window_min_us: number;
  window_max_us: number;
  peak_buffered_us: number;
  dropped_nonkey: number;
  shrank: number;
  fell_back: number;   /* mirrors the .d.ts — task 2.3's fallback event, reported once */
}

/* Mirrors the .d.ts — see the note at the top of the file. */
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

/* Mirrors the .d.ts — see the note at the top of the file. */
export interface HwProbeStep {
  step: string;
  result: number;
}

/* Mirrors the .d.ts — see the note at the top of the file. */
export interface HwProbeCodec {
  mime: string;
  steps: HwProbeStep[];
  failed_at: number;
}

/* Mirrors the .d.ts — see the note at the top of the file. */
export interface HwProbeResult {
  avc: HwProbeCodec;
  hevc: HwProbeCodec;
}

export function hwProbe(): HwProbeResult {
  return native.hwProbe();
}

/* Mirrors the .d.ts — see the note at the top of the file. */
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

/* Mirrors the .d.ts — see the note at the top of the file.  Takes ~2 s. */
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

/* The three adaptation modes as the ArkTS side names them — the same values render_gles.h
 * defines.  The demo page imports these instead of spelling numbers. */
export const RENDER_MODE_LETTERBOX: number = 0;
export const RENDER_MODE_CROPFILL: number = 1;
export const RENDER_MODE_STRETCH: number = 2;

/* Mirrors the .d.ts — see the note at the top of the file.  These throw on failure; the demo
 * page try/catches, as it already does for the probes. */
export function registerXComponent(surfaceId: string, width: number, height: number): void {
  native.registerXComponent(surfaceId, width, height);
}

export function playVideo(url: string, streamIndex: number, mode: number): void {
  native.playVideo(url, streamIndex, mode);
}

export function setMode(mode: number): void {
  native.setMode(mode);
}

export function stopVideo(): void {
  native.stopVideo();
}

/* The V-flip switch (the .d.ts has the measurements).  Not a feature: a platform fact the demo
 * asks for from productModel, because the emulator's GL stack draws the authored quad upside
 * down while the DEL-AL20 does not. */
export function setRenderFlip(handle: number, on: boolean): void {
  native.setRenderFlip(handle, on);
}

/* Mirrors the .d.ts — see the note at the top of the file.  Task 4.1: the payload grew the
 * instance field (the ArkTS routing); the mirror follows the .d.ts. */
export function setRgbFallbackCallback(cb: (buffer: ArrayBuffer, width: number, height: number,
                                            stride: number, instance: number) => void): void {
  native.setRgbFallbackCallback(cb);
}

/* Mirrors the .d.ts — see the note at the top of the file. */
export function setSpeed(rate: number): void {
  native.setSpeed(rate);
}

/* Mirrors the .d.ts — see the note at the top of the file. */
export interface ClocksResult {
  audio_us: number;
  video_us: number;
}

export function clocks(): ClocksResult {
  return native.clocks();
}

/* Mirrors the .d.ts — see the note at the top of the file.  Task 3.1's panel status. */
export interface PlaybackStatus {
  position_us: number;
  buffered_us: number;
  duration_us: number;
}

export function playbackStatus(): PlaybackStatus {
  return native.playbackStatus();
}

/* Mirrors the .d.ts — see the note at the top of the file.  Task 3.2's gesture verbs. */
export function seekTo(targetUs: number): void {
  native.seekTo(targetUs);
}

export function setVolume(vol: number): void {
  native.setVolume(vol);
}

/* Mirrors the .d.ts — see the note at the top of the file.  Task 3.3's track switch. */
export function selectAudioTrack(streamIndex: number): void {
  native.selectAudioTrack(streamIndex);
}

/* Mirrors the .d.ts (task 3.6's subtitle switch — the request pattern; -2 = off). */
export function selectSubtitleTrack(streamIndex: number): void {
  native.selectSubtitleTrack(streamIndex);
}

/* Task 2.8: the ffmpeg command-line entry (D7).  Thin pass-through like the rest of this
 * file — args is the full argv including the program name, and the Promise resolves with
 * the CLI's exit code.  The queueing and the internal lock are the native side's (see the
 * .d.ts note and cyplayer/src/main/cpp/ffmain.h); the async shape is what lets two ArkTS
 * calls overlap, which is what the lock is there for. */
export function ffmpegCommand(args: string[]): Promise<number> {
  return native.ffmpegCommand(args);
}

/* Task 5.5 (spec render-pipeline 截图): the current frame as image data, both render paths
 * answering (the .d.ts states the shape).  The panel's 截图 entry calls this; the demo's
 * screenshot button wires it the same way. */
export interface ScreenshotResult {
  buffer: ArrayBuffer;
  width: number;
  height: number;
  stride: number;
}
export function screenshot(handle?: number): Promise<ScreenshotResult> {
  return native.screenshot(handle ?? 0);
}

/* Mirrors the .d.ts — task 6.2's test hook (test-only; the .d.ts note says why). */
export function setForceFallback(handle: number, on: boolean): void {
  native.setForceFallback(handle, on);
}

/* Mirrors the .d.ts — see the note at the top of the file.  Task 2.9's subtitle decode +
 * parse; the measured facts the baseline records are in cyplayer/src/main/cpp/subtitles.h. */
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
                               startUs?: number): SubtitleTrack {
  return native.subtitleEvents(url, streamIndex, startUs);
}

/* Task 2.7: the state machine, the event bridge consumer, and the settings model (D8/D9) live
 * in src/main/ets/PlayerCore.ets — re-exported here rather than mirrored, because unlike the
 * .d.ts shapes above, this one has behavior and duplicating behavior is duplicating bugs.
 * The transition table and the one-way propagation rule are stated in that file's header. */
export { PlayerCore, PlayerState, stateName, getGlobalDefaults, setGlobalDefault } from './src/main/ets/PlayerCore';
export type { PlayerSettings } from './src/main/ets/PlayerCore';

/* Task 3.1's control panel (ui-layer 控制面板) — the component and its testable model,
 * re-exported rather than mirrored (the rule the PlayerCore block above states). */
export { PanelModel, ControlPanel } from './src/main/ets/ControlPanel';
export type { ControlPanelCallbacks } from './src/main/ets/ControlPanel';

/* Task 3.2's gesture layer (ui-layer 手势控制) — the component and its testable model,
 * re-exported on the same rule as the two blocks above. */
export { GestureModel, GestureLayer } from './src/main/ets/GestureLayer';
export type { GestureVerbs, GestureGate } from './src/main/ets/GestureLayer';

/* Task 3.3's data-driven menu panel (ui-layer 更多设置面板) — same split, same rule. */
export { MenuModel, MenuPanel } from './src/main/ets/MenuPanel';
export type { MenuEntry, MenuSubItem, MenuSlider } from './src/main/ets/MenuPanel';

/* Task 3.4's breakpoint system (ui-layer 响应式布局, D11) — the pure model and the window
 * wiring, re-exported on the same rule as the blocks above. */
export { BreakpointTracker, breakpointForWidth, layoutFor, controlRowMinWidthVp,
  BP_BOUNDARIES, BP_TIER_MIN } from './src/main/ets/Breakpoint';
export type { BreakpointTier, LayoutPanel } from './src/main/ets/Breakpoint';
export { attachBreakpoint } from './src/main/ets/BreakpointObserver';

/* Task 3.5's customization surface (settings-api 可定制项) and the loading/feedback components
 * — the pure model and the resolve layer, re-exported on the same rule as the blocks above. */
/* Task 4.1 (D10): the instance registry + the surface lifecycle — thin pass-throughs like the
 * rest of this file (the .d.ts states the contract; PlayerCore drives them). */
export function createInstance(): number { return native.createInstance(); }
export function bindSurface(handle: number, surfaceId: string, w: number, h: number): void {
  native.bindSurface(handle, surfaceId, w, h);
}
export function unbind(handle: number): void { native.unbind(handle); }
export function rendererCount(): number { return native.rendererCount(); }

export { LoadingModel, resolveUi, uiDefault, setUiDefault, isUiKey, UI_KEYS } from './src/main/ets/UiSettings';
export type { UiStyle } from './src/main/ets/UiSettings';
export { LoadingIndicator } from './src/main/ets/LoadingIndicator';

/* Task 3.6's subtitle display end (the 字幕轨 requirement's other half) — same split, same
 * rule: the model is pure, the component is thin, both re-exported. */
export { SubtitleModel, SubtitleView } from './src/main/ets/Subtitles';

/* Task 4.2's visibility model (the 可见性驱动策略 core, D10) — pure, re-exported on the same
 * rule; the list component's thin wiring feeds it the framework's visible-item callbacks. */
export { VisibilityModel } from './src/main/ets/VisibilityModel';
export type { VisibilityCb } from './src/main/ets/VisibilityModel';

/* Task 5.1 (D13): the unified control surface — the interface both kernels implement (the
 * spec's 统一控制动词: 同名同形, capability subset, no promised interchangeability) — and
 * kernel A's adapter, re-exported on the same rule as the blocks above. */
export { AVPlayerCore } from './src/main/ets/AVPlayerCore';
export type { PlayerKernel, KernelCaps } from './src/main/ets/PlayerKernel';
