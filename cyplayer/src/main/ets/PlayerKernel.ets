/*
 * Task 5.1 (D13) — the unified control surface.  Both kernels expose these verbs with the
 * same names and the same shapes, so integrator code holds a PlayerKernel and never branches
 * (the spec's 统一控制动词: 形状一致, 能力不对等 — it explicitly refuses to promise the two
 * kernels are interchangeable, and D13 keeps the master/servant split honest: kernel B (the
 * FFmpeg core, PlayerCore) is the main kernel; kernel A (the system player, AVPlayerCore) is
 * the restricted subset).
 *
 * The shape contract is the METHOD SET and the callback signatures.  The semantics each file
 * states are its own: PlayerCore's header carries the transition table (D9 — the machine is
 * ArkTS-side, both kernels run the same table); AVPlayerCore's header states its subset —
 * what applies, what is stored, what lands async.  What the two share, per D13, is this
 * surface and the surface-lifecycle contract (D10's bind/unbind) — not the render pipeline.
 */
import { PlayerState } from './PlayerCore';
import { ScreenshotResult, MediaOptions } from './PlaybackMachine';

/* Task 5.2 (the shared-UI requirement): the capability answer the panel gate reads.  The
 * gate HIDES entries an instance cannot serve (the spec's 隐藏或禁用 — hiding is the half
 * this house implements; the scenario allows either).  Both kernels answer this from their
 * own headers' lists — stated subsets, not invented flags. */
export interface KernelCaps {
  clarity: boolean;         /* per-stream/clarity selection — kernel B's (3.3's
                               orchestration); kernel A has none (AVPlayer selects no stream) */
  subtitleSwitch: boolean;  /* kernel B's (3.6); kernel A's system callback is not wired */
  hardwareDecode: boolean;  /* kernel B's decode dispatch (D6); AVPlayer exposes no knob */
  bufferWindow: boolean;    /* settings-api items kernel B acts on; AVPlayer exposes none */
  deinterlace: boolean;
}

/* Task 3.2 (D5): the status snapshot the panel/progress read — position/buffered/duration in
 * µs.  Both kernels answer it: kernel B reads the native clock, kernel A answers best-effort
 * (the system exposes no buffered API — AVPlayerCore's header states the compromise). */
export interface PlaybackStatus {
  position_us: number;
  buffered_us: number;
  duration_us: number;
  /* fix-4k-hevc-playback D2: optional sync counters — kernel B always fills them (the
   * native loop's two outcomes); kernel A has no frame counters and answers -1 for both.
   * Optional keeps every existing consumer object literal source-compatible. */
  frames_drawn?: number;
  frames_dropped?: number;
}

export interface PlayerKernel {
  /* Task 3.4 (D4/D10): the native instance number the kernel routes by — kernel B's registry
   * handle (0 = the legacy default), kernel A's synthetic routing key (it produces no RGB
   * fallback frames, so the value only needs to not collide).  PlayerView's fallback-sink
   * routing reads it; the control verbs do not. */
  handle: number;
  capabilities(): KernelCaps;
  onStateChange(cb: (s: PlayerState) => void): void;
  onEvent(cb: (type: string, code: number, message: string,
               startUs: number, endUs: number) => void): void;
  onSettingsChange(cb: (key: string, value: number | boolean | string) => void): void;
  getState(): PlayerState;
  setting(key: string): number | boolean | string;
  setSetting(key: string, value: number | boolean | string): void;
  prepare(url: string, streamIndex?: number): boolean;
  /* Task 3.4: the non-blocking open (task 6.3b) — PlayerView opens through this; the state
   * answer arrives via onStateChange.  Kernel A's prepare is already chain-async, so its
   * prepareAsync delegates to prepare. */
  prepareAsync(url: string, streamIndex?: number, options?: MediaOptions): boolean;
  play(): boolean;
  pause(): boolean;
  resume(): boolean;
  stop(): boolean;
  reset(): boolean;
  seek(targetUs: number): void;
  setVolume(vol: number): void;
  setSpeed(rate: number): void;
  bind(surfaceId: string, w: number, h: number): void;
  /* Surface resize (fullscreen / rotation / window resize, 2026-12-22): the view's surface
   * changed pixel size while bound — kernel B refits its renderer's viewport and aspect math;
   * kernel A's system surface sizes itself (no-op).  Not a state transition. */
  resizeSurface(w: number, h: number): void;
  unbind(): void;
  destroy(): void;
  /* Task 3.2 (D5) — the surface the player layer (UI, gestures, panel) needs from the kernel,
   * so PlayerView/ControlPanel never import the .so.  Both kernels answer the full set; the
   * capability gate (KernelCaps) says which answers are MEANINGFUL per kernel — the subset
   * lives in each kernel's header, not in a branch here. */
  status(): PlaybackStatus;
  screenshot(): Promise<ScreenshotResult>;
  selectAudioTrack(streamIndex: number): void;
  selectSubtitleTrack(streamIndex: number): void;
  setFallbackFrameCallback(cb: (buffer: ArrayBuffer, width: number, height: number,
                               stride: number, instance: number) => void): void;
}
