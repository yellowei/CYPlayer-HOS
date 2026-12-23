/*
 * Public surface of the cyffmpeg engine HAR — the optional kernel-B package of the
 * CYPlayer player (@cy/harmonyos-player).
 *
 * What lives here (task 2.3, design D5):
 *   - native passthroughs: probe/probe/status/screenshot/registry + the raw control
 *     verbs, for consumers who diagnose or drive the engine directly (custom-UI path).
 *     What the PLAYER layer calls instead goes through the PlayerKernel interface —
 *     that half lands with the group-3 rewiring.
 *   - (task 3.5) kernel-B self-registration on module load.
 *
 * The interfaces mirror src/main/cpp/types/libcyffmpeg/Index.d.ts by hand: the
 * published API stays independent of the .so's internal shape (same duplication
 * rule as the player package's Index.ets — structurally identical, divergence is a
 * compile error, not a runtime undefined).
 */
import native from 'libcyffmpeg.so';
import { registerKernel } from '@cy/harmonyos-player';
import { FfmpegKernel } from './src/main/ets/FfmpegKernel';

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

/* Mirrors the .d.ts. */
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
 * defines. Consumers building their own UI use these instead of spelling numbers. */
export const RENDER_MODE_LETTERBOX: number = 0;
export const RENDER_MODE_CROPFILL: number = 1;
export const RENDER_MODE_STRETCH: number = 2;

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

/* The V-flip switch: a platform fact, not a feature — the emulator's GL stack draws the
 * authored quad upside down while real devices do not. */
export function setRenderFlip(handle: number, on: boolean): void {
  native.setRenderFlip(handle, on);
}

export function setRgbFallbackCallback(cb: (buffer: ArrayBuffer, width: number, height: number,
                                            stride: number, instance: number) => void): void {
  native.setRgbFallbackCallback(cb);
}

export function setSpeed(rate: number): void {
  native.setSpeed(rate);
}

export interface ClocksResult {
  audio_us: number;
  video_us: number;
}

export function clocks(): ClocksResult {
  return native.clocks();
}

/* fix-4k-hevc-playback D2: the optional sync counters — kernel B fills them on both routes;
 * -1 = not reported.  Kept in step with cyplayer/Index.ets's mirror (one contract). */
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

/* The same numbers for ANY instance (the default-instance twin above only ever answers
 * handle 0).  D2: the counters ride along — not narrowed away. */
export function instanceStatus(handle: number): PlaybackStatus {
  const s = native.statusH(handle);
  return { position_us: s.position_us, buffered_us: s.buffered_us, duration_us: s.duration_us,
           frames_drawn: s.frames_drawn, frames_dropped: s.frames_dropped };
}

export function seekTo(targetUs: number): void {
  native.seekTo(targetUs);
}

export function setVolume(vol: number): void {
  native.setVolume(vol);
}

export function selectAudioTrack(streamIndex: number): void {
  native.selectAudioTrack(streamIndex);
}

export function selectSubtitleTrack(streamIndex: number): void {
  native.selectSubtitleTrack(streamIndex);
}

/* The current frame as image data, both render paths answering (the .d.ts states the shape). */
export interface ScreenshotResult {
  buffer: ArrayBuffer;
  width: number;
  height: number;
  stride: number;
}
export function screenshot(handle?: number): Promise<ScreenshotResult> {
  return native.screenshot(handle ?? 0);
}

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

/* The instance registry + surface lifecycle — thin pass-throughs (the .d.ts states the
 * contract; the player layer drives these through the kernel interface instead). */
export function createInstance(): number { return native.createInstance(); }
export function bindSurface(handle: number, surfaceId: string, w: number, h: number): void {
  native.bindSurface(handle, surfaceId, w, h);
}
export function unbind(handle: number): void { native.unbind(handle); }
export function rendererCount(): number { return native.rendererCount(); }

/* Task 3.3 (split-cyffmpeg-engine, D2): kernel B's adapter — the FFmpeg kernel behind the
 * unified control surface.  A consumer who installs this package gets kernel B available;
 * task 3.5 registers it with the player package's registry on load. */
export { FfmpegKernel };

/* Task 3.5 (split-cyffmpeg-engine, D4): self-registration — importing this package makes
 * kernel B available to the player's registry.  The optionality made executable: install the
 * engine and the default resolution picks kernel B; an explicit 'ffmpeg' ask errors when the
 * engine is absent instead of silently downgrading. */
registerKernel('ffmpeg', () => new FfmpegKernel());
