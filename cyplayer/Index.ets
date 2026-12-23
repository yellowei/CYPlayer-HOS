/*
 * Public export surface for the cyplayer HAR — the promise a consumer installs.
 *
 * openspec change `sdk-consumer`, D19: 导出面就是承诺面.  What lives here is what a third-party
 * project may call and keep calling: the player core and its state machine, the assembled UI
 * pieces, the surface lifecycle, the probe/diagnose entry points a media app genuinely needs
 * (container/stream info, dependency versions, screenshots), and the two kernels' adapters.
 *
 * What does NOT live here: the spike probes (decode ladder, hardware probe, render probe, audio
 * spike), the force-fallback switch, and the scaffold constant.  They are development history
 * with no consumer meaning; they stay reachable from `Internal.ets` for the ohosTest suites and
 * for on-device diagnosis, by relative path, outside the package's `main`.
 *
 * The interfaces here mirror the engine package's types (cyffmpeg
 * src/main/cpp/types/libcyffmpeg/Index.d.ts) by hand.
 * That duplication is on purpose: it keeps the published ArkTS API independent of the
 * .so's internal shape.  They are structurally identical, so the compiler accepts the
 * assignment; if they ever diverge it is a compile error, not a runtime undefined.
 */
import native from 'libcyffmpeg.so';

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

/* Mirrors the .d.ts — see the note at the top of the file.  Task 3.1's panel status.
 * fix-4k-hevc-playback D2: the optional sync counters join the mirror — kernel B fills them
 * on both routes; -1 = not reported.  Optional keeps existing consumer literals compatible. */
export interface PlaybackStatus {
  position_us: number;
  buffered_us: number;
  duration_us: number;
  frames_drawn?: number;
  frames_dropped?: number;
}

export function playbackStatus(): PlaybackStatus {
  return native.playbackStatus();
}

/* Task 6.3b interstitial: the same numbers for ANY instance (the panel and PlayerView need
 * them for registry players — the no-argument twin above only ever answers the default).
 * fix-4k-hevc-playback D2: the counters ride along — "playing with zero frames" must be
 * visible here too, not narrowed away. */
export function instanceStatus(handle: number): PlaybackStatus {
  const s = native.statusH(handle);
  return { position_us: s.position_us, buffered_us: s.buffered_us, duration_us: s.duration_us,
           frames_drawn: s.frames_drawn, frames_dropped: s.frames_dropped };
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

/* Task 2.8's ffmpeg command-line entry (D7) used to sit here.  It moved to `Internal.ets` on
 * 2026-12-05: arbitrary argv is not something a HAR can promise — see the note there. */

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
export { PlayerCore, PlayerState, stateName, getGlobalDefaults, setGlobalDefault,
  redactUrl } from './src/main/ets/PlayerCore';
export type { PlayerSettings, MediaOptions } from './src/main/ets/PlayerCore';

/* Task 3.3 (split-cyffmpeg-engine, D2): the pure machine + the settings read/propagation hooks
 * a kernel-B adapter in cyffmpeg needs — FfmpegKernel runs the same transition table and the
 * same one-way propagation as PlayerCore, so the pure unit is part of the published surface
 * (the engine package depends on the player package and consumes these). */
export { PlaybackMachine, globalDefault, onGlobalDefaultChange } from './src/main/ets/PlaybackMachine';

/* Task 3.4 (split-cyffmpeg-engine, D4): the kernel registry — a consumer picks the kernel
 * ('ffmpeg' / 'system' / default), and the engine package self-registers its factory on load
 * (task 3.5).  An explicit 'ffmpeg' ask that is not registered errors (names the missing
 * install); the default resolves to the engine when present, else the system kernel. */
export { registerKernel, resolveKernel, isKernelRegistered } from './src/main/ets/KernelRegistry';

/* Task 3.1's control panel (ui-layer 控制面板) — the component and its testable model,
 * re-exported rather than mirrored (the rule the PlayerCore block above states). */
export { PanelModel, ControlPanel } from './src/main/ets/ControlPanel';
export type { ControlPanelCallbacks, QuickEntry } from './src/main/ets/ControlPanel';

/* Task 3.2's gesture layer (ui-layer 手势控制) — the component and its testable model,
 * re-exported on the same rule as the two blocks above. */
export { GestureModel, GestureLayer } from './src/main/ets/GestureLayer';
export type { GestureVerbs, GestureGate } from './src/main/ets/GestureLayer';

/* Task 3.3's data-driven menu panel (ui-layer 更多设置面板) — same split, same rule. */
export { MenuModel, MenuPanel } from './src/main/ets/MenuPanel';
export type { MenuEntry, MenuSubItem, MenuSlider, MenuLayout } from './src/main/ets/MenuPanel';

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

/* refine-player-ux 2.1 (D-ux3): the pure human-readable time formatter (µs → 01:23:45 shape,
 * --:-- when the duration is unknown) — both panel ends and the seek preview bubble consume it. */
export { formatTimeUs } from './src/main/ets/TimeFormat';
export { LoadingIndicator } from './src/main/ets/LoadingIndicator';

/* Task 3.6's subtitle display end (the 字幕轨 requirement's other half) — same split, same
 * rule: the model is pure, the component is thin, both re-exported. */
export { SubtitleModel, SubtitleView } from './src/main/ets/Subtitles';

/* Task 4.2's visibility model (the 可见性驱动策略 core, D10) — pure, re-exported on the same
 * rule; the list component's thin wiring feeds it the framework's visible-item callbacks.
 * Task 4.1's PlayerView takes that whole policy over (its `active` is the contract); the model
 * stays exported for hosts that drive their own container. */
export { VisibilityModel } from './src/main/ets/VisibilityModel';
export type { VisibilityCb } from './src/main/ets/VisibilityModel';

/* Task 4.1: the assembled player — the XComponent, the panel, the gestures, the loading ring,
 * the subtitles and the surface lifecycle in one component.  Its `src`/`active` pair is the
 * whole integration. */
export { PlayerView, PlayerViewController } from './src/main/ets/PlayerView';
export type { PlayerViewCallbacks } from './src/main/ets/PlayerView';

/* Task 5.1 (D13): the unified control surface — the interface both kernels implement (the
 * spec's 统一控制动词: 同名同形, capability subset, no promised interchangeability) — and
 * kernel A's adapter, re-exported on the same rule as the blocks above. */
export { AVPlayerCore } from './src/main/ets/AVPlayerCore';
export type { PlayerKernel, KernelCaps } from './src/main/ets/PlayerKernel';
