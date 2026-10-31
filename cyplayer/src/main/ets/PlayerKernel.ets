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

export interface PlayerKernel {
  onStateChange(cb: (s: PlayerState) => void): void;
  onEvent(cb: (type: string, code: number, message: string,
               startUs: number, endUs: number) => void): void;
  onSettingsChange(cb: (key: string, value: number | boolean | string) => void): void;
  getState(): PlayerState;
  setting(key: string): number | boolean | string;
  setSetting(key: string, value: number | boolean | string): void;
  prepare(url: string, streamIndex?: number): boolean;
  play(): boolean;
  pause(): boolean;
  resume(): boolean;
  stop(): boolean;
  reset(): boolean;
  seek(targetUs: number): void;
  setVolume(vol: number): void;
  setSpeed(rate: number): void;
  bind(surfaceId: string, w: number, h: number): void;
  unbind(): void;
  destroy(): void;
}
