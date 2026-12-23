/*
 * Task 5.1 (D13) — kernel A: the system player (@kit.MediaKit AVPlayer) behind the unified
 * control surface (PlayerKernel).  Thin adapter: no native, no EGL — the system media
 * framework renders straight to the same surface (D13: what the two kernels share is the
 * surface-lifecycle contract, not the render pipeline).
 *
 * THE SUBSET, stated because the spec refuses to promise interchangeability and D13 says the
 * differences live in the integration doc, not hidden behind this adapter:
 *   - applies: speed (SNAPPED to the system's steps — PlaybackSpeed is an enum, not a
 *     continuum; the settings range [0.5, 2.0] all have steps), volume, seek, and the state
 *     machine's verbs.
 *   - stored, not applied: renderMode, bufferMinS/bufferMaxS, hardwareDecode, deinterlace —
 *     AVPlayer exposes no such knobs (the panel hides them per-kernel with 5.2).
 *   - the verbs are synchronous like PlayerCore's; AVPlayer's own calls are Promises, so a
 *     legal verb returns true and the system catches up through the state callback.  The
 *     machine's table (D9, PlayerCore's) is enforced HERE, identically, so the shared UI and
 *     the shape test see the same edges on both kernels.
 *   - global defaults: read-through (setting() answers the current global for non-overridden
 *     keys); the immediate push (setGlobalDefault -> live instances) is PlayerCore's registry
 *     today — an AVPlayerCore instance sees a global change on the next read.
 *   - protocols: the system framework reaches local/HTTP(S)/HLS; RTMP/RTSP/smbp fail at
 *     prepare with a distinguishable error — the spec's boundary, landed with 5.2 and carried
 *     by the integration doc.
 *   - the subtitle feed (the 'subtitle' events) is kernel B's — the system's callback is
 *     not wired; the panel hides the entry on this kernel via the capability gate (5.2).
 *
 * D10's split holds: unbind tears down the MECHANISM (for AVPlayer that is stop -> reset —
 * the system detaches the surface there); the state fields (position/speed/volume) survive on
 * THIS side, because the system's own die on reset.  The integrator's policy stops first (the
 * house rule); unbind mid-flight tears down anyway — the same rule the native side runs.
 */
import { media } from '@kit.MediaKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { PlayerState, stateName, globalDefault } from './PlayerCore';
import { PlayerKernel, KernelCaps, PlaybackStatus } from './PlayerKernel';
import { ScreenshotResult, MediaOptions } from './PlaybackMachine';
import { isUiKey, uiDefault } from './UiSettings';

const DOMAIN = 0xC123;
const TAG = 'cyplayer';

/* The system's speed steps within the settings range [0.5, 2.0] (the PlaybackSpeed enum —
 * the members are ordinals, so the snap maps rate -> member). */
const SPEED_STEPS: number[] = [0.5, 1.0, 1.25, 1.5, 1.75, 2.0];

function snapSpeed(rate: number): media.PlaybackSpeed {
  let best = SPEED_STEPS[0];
  for (const s of SPEED_STEPS)
    if (Math.abs(s - rate) < Math.abs(best - rate))
      best = s;
  if (best === 0.5) return media.PlaybackSpeed.SPEED_FORWARD_0_50_X;
  if (best === 1.25) return media.PlaybackSpeed.SPEED_FORWARD_1_25_X;
  if (best === 1.5) return media.PlaybackSpeed.SPEED_FORWARD_1_50_X;
  if (best === 1.75) return media.PlaybackSpeed.SPEED_FORWARD_1_75_X;
  if (best === 2.0) return media.PlaybackSpeed.SPEED_FORWARD_2_00_X;
  return media.PlaybackSpeed.SPEED_FORWARD_1_00_X;
}

/* Task 3.4 (D4): kernel A's synthetic routing keys.  Kernel A produces no RGB fallback frames
 * (the system renders), so its handle is never a native instance number — it only has to not
 * collide with kernel B's registry handles (0..7) when a host mixes the two.  Start clear of
 * that range. */
let nextKernelAHandle: number = 100;

export class AVPlayerCore implements PlayerKernel {
  handle: number = nextKernelAHandle++;
  private av: media.AVPlayer | null = null;
  private state: PlayerState = PlayerState.Idle;
  private overrides: Map<string, number | boolean | string> = new Map();
  private stateCb: ((s: PlayerState) => void) | null = null;
  private eventCb: ((type: string, code: number, message: string,
                     startUs: number, endUs: number) => void) | null = null;
  private settingsCb: ((key: string, value: number | boolean | string) => void) | null = null;
  private surfaceId: string = '';
  private srcFd: number = -1;   /* the app-opened fd the media service inherits (prepare) */
  /* The D10 state fields — these survive the mechanism, because the SYSTEM's fields die on
   * reset.  The adapter is where the state has to live for kernel A. */
  private survivedPositionUs: number = 0;
  private speed: number = 1.0;
  private volume: number = 1.0;
  /* Task 3.2 (D5) stored-not-applied answers (the subset's honest half): kernel A exposes no
   * knob for these — the values are kept so the surface answers uniformly and a future wiring
   * has the ask on record. */
  private audioTrackIndex: number = -1;
  private subtitleTrackIndex: number = -1;
  private fallbackCb: ((buffer: ArrayBuffer, width: number, height: number,
                       stride: number, instance: number) => void) | null = null;

  onStateChange(cb: (s: PlayerState) => void): void { this.stateCb = cb; }
  onEvent(cb: (type: string, code: number, message: string,
               startUs: number, endUs: number) => void): void { this.eventCb = cb; }
  onSettingsChange(cb: (key: string, value: number | boolean | string) => void): void { this.settingsCb = cb; }

  getState(): PlayerState { return this.state; }

  /* Task 5.2: the panel gate's answer — the subset this header states.  Everything the
   * system exposes no knob for answers false; the panel hides those entries. */
  capabilities(): KernelCaps {
    return { clarity: false, subtitleSwitch: false, hardwareDecode: false,
             bufferWindow: false, deinterlace: false };
  }

  /* Effective value: explicit override, else global default (D8) — the same read shape
   * PlayerCore's has; the header states the push half. */
  setting(key: string): number | boolean | string {
    const own = this.overrides.get(key);
    if (own !== undefined)
      return own;
    if (isUiKey(key))
      return uiDefault(key);
    return globalDefault(key);
  }

  setSetting(key: string, value: number | boolean | string): void {
    this.overrides.set(key, value);
    this.applySetting(key, value);
    if (this.settingsCb)
      this.settingsCb(key, value);
  }

  /* The transitions — PlayerCore's table (D9), enforced identically so the shared UI sees the
   * same edges.  Legal -> transition, notify, kick the system.  Illegal -> false, nothing. */
  prepare(url: string, streamIndex?: number): boolean {
    if (this.state !== PlayerState.Idle)
      return false;
    /* Task 5.2 (spec 协议边界 — the dividing line, documented not smoothed): the system
     * framework reaches local/HTTP(S)/HLS; RTMP, RTSP and smbp answer HERE with the
     * distinguishable error the spec asks for, the instance takes the machine's error edge,
     * and reset() returns it to idle for a supported source.  Business that needs these
     * protocols uses the FFmpeg kernel. */
    if (url.startsWith('rtsp://') || url.startsWith('rtsps://') || url.startsWith('rtspu://') ||
        url.startsWith('rtmp://') || url.startsWith('rtmps://') || url.startsWith('rtmpt://') ||
        url.startsWith('smbp://')) {
      this.toError('protocol not supported on kernel A (the system framework cannot reach it) ' +
        '— use the FFmpeg kernel');
      return true;   /* the error edge IS a transition (PlayerCore's shape) */
    }
    void streamIndex;   /* the subset: AVPlayer has no per-stream prepare — the panel hides it */
    this.transition(PlayerState.Prepared);
    this.chain(async (av) => {
      /* A local sandbox path is the APP's mount view — the media service (another process)
       * cannot open it (measured 2026-10-31: prepare dies on the path).  The app-local
       * pattern is an fd the service can inherit; network URLs go through url as-is. */
      if (url.startsWith('/')) {
        const file = fs.openSync(url, fs.OpenMode.READ_ONLY);
        this.srcFd = file.fd;
        av.fdSrc = { fd: file.fd };
      } else {
        av.url = url;
      }
      /* The source setters land ASYNC — the state reaches 'initialized' on the next tick
       * (measured 2026-10-31: setting surfaceId/prepare straight after the setter runs in
       * idle and the system refuses both).  Wait for the callback — it is the truth. */
      await this.waitForState('initialized', 3000);
      /* surfaceId is settable first in 'initialized' (the typings' rule) — now it is. */
      if (this.surfaceId)
        av.surfaceId = this.surfaceId;
      await av.prepare();
    });
    return true;
  }

  /* Task 3.4: the non-blocking open — kernel A's prepare is already chain-async (the system
   * catches up via callbacks), so this delegates; the options ride the same path (kernel A has
   * no per-stream prepare, and credentials for network sources ride the URL). */
  prepareAsync(url: string, streamIndex?: number, options?: MediaOptions): boolean {
    void options;
    return this.prepare(url, streamIndex);
  }

  play(): boolean {
    if (this.state !== PlayerState.Prepared && this.state !== PlayerState.Paused)
      return false;
    if (this.state === PlayerState.Paused)
      return this.resume();
    this.transition(PlayerState.Playing);
    this.chain((av) => av.play());
    return true;
  }

  pause(): boolean {
    if (this.state !== PlayerState.Playing)
      return false;
    this.transition(PlayerState.Paused);
    this.chain((av) => av.pause());
    return true;
  }

  resume(): boolean {
    if (this.state !== PlayerState.Paused)
      return false;
    this.transition(PlayerState.Playing);
    this.chain((av) => av.play());   /* AVPlayer: play() from paused is the resume edge */
    return true;
  }

  stop(): boolean {
    if (this.state === PlayerState.Idle)
      return false;
    this.transition(PlayerState.Stopped);
    this.chain((av) => av.stop());
    return true;
  }

  reset(): boolean {
    if (this.state !== PlayerState.Error && this.state !== PlayerState.Stopped &&
        this.state !== PlayerState.Completed)
      return false;
    this.transition(PlayerState.Idle);
    this.chain((av) => av.reset());
    return true;
  }

  /* The direct verbs — the gesture layer's fire-and-forget shape (the .d.ts states it for
   * kernel B; the system's seek/setVolume/setSpeed are the same kind of call). */
  seek(targetUs: number): void {
    this.survivedPositionUs = targetUs;   /* the D10 field — the adapter's own (the system's
                                             position dies on reset; this one survives) */
    if (this.av)
      this.av.seek(Math.floor(targetUs / 1000));   /* the house unit is µs; AVPlayer speaks ms */
  }

  setVolume(vol: number): void {
    this.volume = vol;
    if (this.av)
      this.av.setVolume(vol);
  }

  setSpeed(rate: number): void {
    this.speed = rate;
    const step = snapSpeed(rate);
    if (!isExactStep(rate))
      hilog.info(DOMAIN, TAG, 'kernel A speed snapped (the system steps — the subset)');
    if (this.av)
      this.av.setSpeed(step);
  }

  /* Task 3.2 (D5) — the full set, subset semantics (this header states them). */
  status(): PlaybackStatus {
    /* AVPlayer exposes no buffered API — best-effort: position doubles as buffered (the
     * progress bar's buffered indicator runs with playback; the design's open question,
     * answered honestly rather than invented). */
    const posMs = this.av ? this.av.currentTime : -1;
    const durMs = this.av ? this.av.duration : -1;
    const pos = posMs >= 0 ? Math.floor(posMs * 1000) : this.survivedPositionUs;
    /* fix-4k-hevc-playback D2: kernel A exposes no frame counters — -1 is the contract
     * ("not supported"), distinct from kernel B's real counts; the time fields are untouched. */
    return { position_us: pos, buffered_us: pos, duration_us: durMs >= 0 ? Math.floor(durMs * 1000) : -1,
             frames_drawn: -1, frames_dropped: -1 };
  }

  screenshot(): Promise<ScreenshotResult> {
    /* Gate now, wire later (the design's open question): kernel A has no frame-grab API —
     * the panel gates the entry per caps; a caller that asks gets a uniform zero frame + a
     * log line, not a rejection (the promise shape stays uniform, no caller branching). */
    hilog.info(DOMAIN, TAG, 'kernel A screenshot: not wired (zero frame)');
    const frame: ScreenshotResult = { buffer: new ArrayBuffer(0), width: 0, height: 0, stride: 0 };
    return Promise.resolve(frame);
  }

  selectAudioTrack(streamIndex: number): void {
    this.audioTrackIndex = streamIndex;   /* stored — AVPlayer auto-selects (no knob) */
  }

  selectSubtitleTrack(streamIndex: number): void {
    this.subtitleTrackIndex = streamIndex;   /* stored — the system callback is not wired */
  }

  setFallbackFrameCallback(cb: (buffer: ArrayBuffer, width: number, height: number,
                               stride: number, instance: number) => void): void {
    this.fallbackCb = cb;   /* stored — kernel A renders via the system, no GL fallback path */
  }

  /* D10's surface lifecycle.  bind before prepare is the house order (the demo, the tests);
   * the typings want surfaceId set first in 'initialized' — prepare's chain applies it there. */
  bind(surfaceId: string, w: number, h: number): void {
    void w; void h;   /* the system sizes itself to the surface */
    this.surfaceId = surfaceId;
    if (this.av && this.state !== PlayerState.Idle && this.state !== PlayerState.Error)
      this.chain(async (av) => { av.surfaceId = surfaceId; });   /* updatable post-prepare */
  }

  resizeSurface(w: number, h: number): void {
    /* Symmetry only (D13's shared member set): the system player sizes itself to the surface. */
    void w; void h;
  }

  unbind(): void {
    /* D10: unbind tears down the MECHANISM; the state fields survive.  For AVPlayer the
     * mechanism teardown is stop -> reset (the system detaches the surface there).  The
     * machine's state field stays where the integrator left it — PlayerCore's unbind does
     * not touch it either. */
    this.surfaceId = '';
    if (!this.av)
      return;
    if (this.state === PlayerState.Prepared || this.state === PlayerState.Playing ||
        this.state === PlayerState.Paused)
      this.chain(async (av) => { await av.stop(); await av.reset(); });
    else if (this.state === PlayerState.Stopped || this.state === PlayerState.Completed ||
             this.state === PlayerState.Error)
      this.chain((av) => av.reset());
  }

  destroy(): void {
    if (this.av) {
      const av = this.av;
      this.av = null;
      this.surfaceId = '';
      av.release().then(() => {
        this.closeSrc();
      }).catch((e: BusinessError) => {
        hilog.warn(DOMAIN, TAG, 'kernel A release skipped: %{public}s', e.message);
        this.closeSrc();
      });
    }
  }

  private closeSrc(): void {
    if (this.srcFd >= 0) {
      fs.closeSync(this.srcFd);   /* the fd-number variant (the harness memory's trap) */
      this.srcFd = -1;
    }
  }

  /* --- internals --- */

  private ensure(): Promise<media.AVPlayer> {
    if (this.av)
      return Promise.resolve(this.av);
    return media.createAVPlayer().then((av) => {
      this.av = av;
      this.wire(av);
      return av;
    });
  }

  private waiters: Map<string, () => void> = new Map();

  private waitForState(s: string, ms: number): Promise<void> {
    return new Promise<void>((resolve, reject) => {
      const t = setTimeout(() => {
        this.waiters.delete(s);
        reject(new Error('timeout waiting for ' + s));
      }, ms);
      this.waiters.set(s, () => {
        clearTimeout(t);
        resolve();
      });
    });
  }

  private wire(av: media.AVPlayer): void {
    av.on('stateChange', (state: media.AVPlayerState) => {
      const w = this.waiters.get(state);
      if (w) {
        this.waiters.delete(state);
        w();
      }
      const mapped = this.mapState(state);
      /* The verbs already announced their edges (the table is enforced here); the callback is
       * the truth-teller for the edges the table takes from events — and for the error edge. */
      if (mapped !== null && mapped !== this.state)
        this.transition(mapped);
    });
    av.on('endOfStream', () => {
      if (this.state === PlayerState.Playing)
        this.transition(PlayerState.Completed);   /* the table's event edge */
      if (this.eventCb)
        this.eventCb('completed', 0, '', 0, 0);
    });
    av.on('bufferingUpdate', (infoType: media.BufferingInfoType) => {
      /* Edges only — the percentage/cached-duration reports are not edges, and forwarding
       * them would flood the bridge (3.5's measured lesson). */
      if (!this.eventCb)
        return;
      if (infoType === media.BufferingInfoType.BUFFERING_START)
        this.eventCb('buffering', 0, '', 0, 0);
      else if (infoType === media.BufferingInfoType.BUFFERING_END)
        this.eventCb('buffered', 0, '', 0, 0);
    });
    av.on('error', (err: BusinessError) => {
      this.toError(err.message);   /* the machine's event edge; the reason rides the event */
    });
  }

  private mapState(s: media.AVPlayerState): PlayerState | null {
    if (s === 'prepared') return PlayerState.Prepared;
    if (s === 'playing') return PlayerState.Playing;
    if (s === 'paused') return PlayerState.Paused;
    if (s === 'completed') return PlayerState.Completed;
    if (s === 'stopped') return PlayerState.Stopped;
    if (s === 'error') return PlayerState.Error;
    return null;   /* idle/initialized/released — the machine's own edges own those */
  }

  private chain(step: (av: media.AVPlayer) => Promise<void>): void {
    this.ensure().then(step).catch((e: BusinessError) => {
      this.toError(e.message ?? 'system player failure');
    });
  }

  private applySetting(key: string, value: number | boolean | string): void {
    if (key === 'speed' && this.state !== PlayerState.Idle)
      this.setSpeed(value as number);   /* the header's applies list */
    /* the rest: stored (the overrides map IS the storage) — AVPlayer exposes no knob. */
  }

  private transition(to: PlayerState): void {
    hilog.info(DOMAIN, TAG, 'kernel A state %{public}s -> %{public}s',
      stateName(this.state), stateName(to));
    this.state = to;
    if (this.stateCb)
      this.stateCb(to);
  }

  private toError(reason: string): void {
    hilog.warn(DOMAIN, TAG, 'kernel A error edge: %{public}s', reason);
    this.state = PlayerState.Error;
    if (this.stateCb)
      this.stateCb(PlayerState.Error);
    if (this.eventCb)
      this.eventCb('error', -1, reason, 0, 0);   /* the distinguishable info the spec wants */
  }
}

function isExactStep(rate: number): boolean {
  for (const s of SPEED_STEPS)
    if (s === rate)
      return true;
  return false;
}
