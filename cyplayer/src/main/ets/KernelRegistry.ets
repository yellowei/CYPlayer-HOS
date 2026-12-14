/*
 * Task 3.4 (split-cyffmpeg-engine, D4) — the kernel registry and its resolution.
 *
 * The optionality the split exists for, made executable: a consumer installs the player package
 * (kernel A, always present) and MAY install the engine package (@cy/harmonyos-ffmpeg, kernel B).
 * The engine self-registers its factory on load (task 3.5); this file decides which kernel a
 * player instance runs on.
 *
 * THE RESOLUTION (D4), stated because "default" hides a decision:
 *   - 'ffmpeg'  -> the registered engine.  An EXPLICIT ask that is not registered is an ERROR,
 *     not a silent downgrade — the host asked for kernel B and the engine is missing; throwing
 *     names the missing install instead of quietly running a weaker player.
 *   - 'system'  -> kernel A (AVPlayerCore), always present.
 *   - default ('' or anything else) -> kernel B WHEN registered, else kernel A.  This is the
 *     optionality default: install the engine and you get it for free; don't, and the player
 *     still works on the system kernel.
 */
import { PlayerKernel } from './PlayerKernel';
import { AVPlayerCore } from './AVPlayerCore';

type KernelFactory = () => PlayerKernel;

const registry: Map<string, KernelFactory> = new Map();

/* The engine package calls this on load (task 3.5): registerKernel('ffmpeg', () => new
 * FfmpegKernel()).  A host may also call it to supply its own kernel-B factory. */
export function registerKernel(name: string, factory: KernelFactory): void {
  registry.set(name, factory);
}

export function isKernelRegistered(name: string): boolean {
  return registry.has(name);
}

/* Which kernel a player instance runs on (the resolution D4 states). */
export function resolveKernel(choice: string): PlayerKernel {
  if (choice === 'system')
    return new AVPlayerCore();
  if (choice === 'ffmpeg') {
    const factory = registry.get('ffmpeg');
    if (!factory)
      throw new Error('kernel "ffmpeg" requested but not registered — install @cy/harmonyos-ffmpeg');
    return factory();
  }
  /* The optionality default: engine when present, system kernel otherwise. */
  const ffmpeg = registry.get('ffmpeg');
  if (ffmpeg)
    return ffmpeg();
  return new AVPlayerCore();
}
