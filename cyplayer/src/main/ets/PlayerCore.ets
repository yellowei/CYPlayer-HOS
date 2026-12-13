/*
 * Task 2.7 — the ArkTS state machine, the event bridge consumer, and the settings model.
 *
 * D9 put the machine HERE (pure logic, cheap to test — the source project's 4700-line decoder
 * had zero test coverage on exactly this); native only opens, starts, pauses, stops, and
 * reports.  D8 replaced the source's process-level singleton with per-instance settings +
 * global defaults, propagation strictly one-way: global -> instance.
 *
 * THE TRANSITION TABLE, stated exactly because "rejects illegal transitions" hides a decision:
 *   Idle      -> Preparing  prepareAsync(url) started (task 6.3b — the open is on native's thread)
 *   Preparing -> Prepared   the native 'prepared' event
 *   Preparing -> Error      the native 'error' event (the reason rides it)
 *   Preparing -> Stopped    stop()/unbind() during the open: the cancel is confirmed by the
 *                           'error' event ("open cancelled by the caller")
 *   Idle      -> Prepared   prepare(url) ok  (the synchronous twin — tests and CLI-shaped callers)
 *   Prepared  -> Playing    play()
 *   Playing   -> Paused     pause()
 *   Paused    -> Playing    resume()  (and play() — the spec's "pause then execute play")
 *   Playing   -> Completed  the native 'completed' event, after the drain
 *   Prepared | Playing | Paused | Completed -> Stopped   stop()
 *   any live  -> Error      prepare/play failure (native throws; the reason rides the event)
 *   Error | Stopped | Completed -> Idle   reset()  ("the instance can be reset and reused")
 * Anything else is illegal: the call is REJECTED — return false, no state change, no callback.
 * Every legal transition fires the state callback (the spec's "each transition notifies").
 *
 * One verb set, two lives (3.1): `prepare/play/pause/resume/stop` route by handle — a core created
 * by bind() drives its own registry instance through the _h entry points; a core that never bound
 * stays the default instance (handle 0), which native still allows only one owner of.  The old
 * `*On` duplicates are gone: two names for one state machine is how the two vocabularies drifted.
 * Settings that have a native primitive today (speed, render mode) are
 * applied to native when set on the instance that owns native; the buffer window, the hardware
 * decode switch, and deinterlace are stored here and applied by the pipeline that consumes
 * them — the playback loop does not run decode.c's window yet, and saying otherwise would be
 * a comment lying in the code.
 *
 * Thread contract (settings-api): callbacks land on the JS thread — on HarmonyOS that is what
 * the threadsafe function delivers them on (D7).  Callers must not assume main-thread-only.
 */
import native from 'libcyplayer_native.so';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { isUiKey, uiDefault, setUiDefault } from './UiSettings';
import { PlayerKernel, KernelCaps } from './PlayerKernel';   /* task 5.1 (D13): the surface both kernels share */

const DOMAIN = 0xC123;
const TAG = 'cyplayer';

/* Task 5.3: credentials and protocol switches that do not have to travel in the URL.
 *
 * Why it exists: a URL with a password in it leaks by construction — it ends up in a log line,
 * an error toast, a window title, a crash dump.  Passing the password here means the string the
 * host composes, stores, logs and displays can stay credential-free, and native splices the
 * userinfo into a frame-local copy that never escapes the open.
 *
 * The old in-URL spelling keeps working; `verifyHost` is the one thing it could never express
 * (ffmpeg's sftp client does not parse a '?' query — measured, see docs/integration.md). */
export interface MediaOptions {
  user?: string;
  password?: string;
  verifyHost?: boolean;
  /* sftp + verifyHost: the known_hosts file to check against.  Undefined means libssh's
   * default ($HOME/.ssh/known_hosts, i.e. /.ssh/known_hosts in this process — which is why a
   * host that wants verification working passes this explicitly, typically a file it staged
   * into its own sandbox). */
  knownHosts?: string;
}

/* `scheme://user:secret@host/path` -> `scheme://user:***@host/path`, mirroring native's
 * demux_redact_url.  Hosts displaying a source anywhere (title, list item, error line) should
 * pass it through here first; PlayerView does that for the title it derives itself. */
export function redactUrl(url: string): string {
  const scheme = url.indexOf('://');
  if (scheme < 0)
    return url;
  const authStart = scheme + 3;
  const slash = url.indexOf('/', authStart);
  const authEnd = slash < 0 ? url.length : slash;
  const auth = url.substring(authStart, authEnd);
  const at = auth.lastIndexOf('@');
  if (at < 0)
    return url;
  const colon = auth.substring(0, at).indexOf(':');
  if (colon < 0)
    return url;   /* user only — nothing secret to hide */
  return url.substring(0, authStart) + auth.substring(0, colon) + ':***' + url.substring(authStart + at);
}

export enum PlayerState {
  Idle = 0, Prepared, Playing, Paused, Completed, Error, Stopped,
  /* Task 6.3b: the open runs on native's own thread now — this is the state the machine sits
   * in while it waits for the "prepared"/"error" event.  Appended (not inserted) so the six
   * numbers the panel and the tests already compare do not move. */
  Preparing,
}

export function stateName(s: PlayerState): string {
  switch (s) {
    case PlayerState.Idle: return 'idle';
    case PlayerState.Prepared: return 'prepared';
    case PlayerState.Playing: return 'playing';
    case PlayerState.Paused: return 'paused';
    case PlayerState.Completed: return 'completed';
    case PlayerState.Error: return 'error';
    case PlayerState.Stopped: return 'stopped';
    case PlayerState.Preparing: return 'preparing';
    default: return 'unknown';
  }
}

/* The settings that exist today.  The icons/colors the settings-api spec lists are the UI
 * layer's (3.x); these are the ones the native layers can act on.  Defaults match what the
 * pipeline has always run with: speed 1.0, letterbox, no window ceiling (0/0 = the
 * baseline-matching run's setting — decode.h), software decode, no deinterlace. */
export interface PlayerSettings {
  speed: number;            /* [0.5, 2.0] — the settings discussion's range */
  renderMode: number;       /* the HAR's RENDER_MODE_* */
  bufferMinS: number;       /* seconds; 0/0 = no ceiling */
  bufferMaxS: number;
  hardwareDecode: boolean;  /* h264/h265 only (D6); applied by the decode dispatch */
  deinterlace: boolean;
}

/* The frame the player last drew, RGBA with `stride` bytes per row (same shape as the .d.ts's,
 * declared here so an instance can hand one back without importing the entry). */
export interface ScreenshotResult {
  buffer: ArrayBuffer;
  width: number;
  height: number;
  stride: number;
}

/* Mirrors the .d.ts's PlayerEvent by hand — the same convention cyplayer/Index.ets states at
 * its top: the published ArkTS API stays independent of the .so's internal shape.  (The
 * default-import binding of the .so is a value; naming a type through it is not ArkTS.) */
interface NativePlayerEvent {
  type: string;
  code: number;
  message: string;
  start_us: number;   /* task 3.6: the subtitle display window (the .d.ts grew the fields) */
  end_us: number;
  instance: number;   /* task 4.1 (D10): which instance the event belongs to — the dispatch
                         routes by this; 0 = the legacy default */
}

/* The global defaults object (D8).  setGlobalDefault propagates to live instances'
 * NON-overridden items immediately; an instance's explicit override never leaks here and
 * never writes back — the propagation is one-way, global -> instance, full stop. */
const globalDefaults: PlayerSettings = {
  speed: 1.0,
  renderMode: 0,          /* RENDER_MODE_LETTERBOX */
  bufferMinS: 0,
  bufferMaxS: 0,
  hardwareDecode: false,
  deinterlace: false,
};

export function getGlobalDefaults(): PlayerSettings {
  return {
    speed: globalDefaults.speed,
    renderMode: globalDefaults.renderMode,
    bufferMinS: globalDefaults.bufferMinS,
    bufferMaxS: globalDefaults.bufferMaxS,
    hardwareDecode: globalDefaults.hardwareDecode,
    deinterlace: globalDefaults.deinterlace,
  };
}

/* The live-instance registry the propagation walks.  Module-level like the source project's
 * singleton it replaces — but for DEFAULTS only; per-instance state lives on the instance. */
const liveInstances: PlayerCore[] = [];

/* The global default for one key, read through the switch rather than a Record cast —
 * ArkTS treats interfaces nominally, and a cast to Record<string, ...> is the kind of thing
 * that compiles today and argues tomorrow. */
export function globalDefault(key: string): number | boolean | string {   /* exported for AVPlayerCore (5.1) */
  if (isUiKey(key))
    return uiDefault(key);   /* the UI layer's keys live in UiSettings's table (3.5) */
  switch (key) {
    case 'speed': return globalDefaults.speed;
    case 'renderMode': return globalDefaults.renderMode;
    case 'bufferMinS': return globalDefaults.bufferMinS;
    case 'bufferMaxS': return globalDefaults.bufferMaxS;
    case 'hardwareDecode': return globalDefaults.hardwareDecode;
    case 'deinterlace': return globalDefaults.deinterlace;
    default: return false;   /* unknown key — the truth is "no default" */
  }
}

export function setGlobalDefault(key: string, value: number | boolean | string): void {
  if (setUiDefault(key, value)) {
    for (const inst of liveInstances)
      inst.applyGlobalDefault(key, value);
    return;
  }
  switch (key) {
    case 'speed': globalDefaults.speed = value as number; break;
    case 'renderMode': globalDefaults.renderMode = value as number; break;
    case 'bufferMinS': globalDefaults.bufferMinS = value as number; break;
    case 'bufferMaxS': globalDefaults.bufferMaxS = value as number; break;
    case 'hardwareDecode': globalDefaults.hardwareDecode = value as boolean; break;
    case 'deinterlace': globalDefaults.deinterlace = value as boolean; break;
    default: return;   /* unknown key — nothing propagates */
  }
  for (const inst of liveInstances)
    inst.applyGlobalDefault(key, value);
}

/* Which PlayerCore owns native right now (single instance until 2.8).  The native event
 * bridge is global; the event belongs to whoever is driving. */
let nativeOwner: PlayerCore | null = null;

export class PlayerCore implements PlayerKernel {
  /* Task 4.1 (D10): 0 = the legacy default path (the single-instance rule that predates the
   * registry — the existing tests and the demo live here); 1+ = a registry instance, allocated
   * on first bind.  The instance lives independently of any surface — bind/unbind below. */
  handle: number = 0;
  private state: PlayerState = PlayerState.Idle;
  private overrides: Map<string, number | boolean | string> = new Map();
  private stateCb: ((s: PlayerState) => void) | null = null;
  private eventCb: ((type: string, code: number, message: string,
                     startUs: number, endUs: number) => void) | null = null;
  private settingsCb: ((key: string, value: number | boolean | string) => void) | null = null;
  /* Task 6.3b: what the caller asked for while an open was in flight.  The terminal event is
   * when each becomes actionable — see settleDeferred(). */
  private preparingStop: boolean = false;
  private unbindPending: boolean = false;
  private destroyPending: boolean = false;

  constructor() {
    liveInstances.push(this);
  }

  /* D9's cheap insurance: the callbacks the spec's scenarios assert on. */
  onStateChange(cb: (s: PlayerState) => void): void { this.stateCb = cb; }
  /* Task 3.6 grew the two timing params (the subtitle window — the display needs to know when
   * to unshow).  Callers that only care about the first three still assign. */
  onEvent(cb: (type: string, code: number, message: string,
               startUs: number, endUs: number) => void): void { this.eventCb = cb; }
  onSettingsChange(cb: (key: string, value: number | boolean | string) => void): void { this.settingsCb = cb; }

  getState(): PlayerState { return this.state; }

  /* Task 5.2 (the panel gate's answer): kernel B serves the settings API it has always
   * served — the header states which items apply where; nothing hides on this kernel. */
  capabilities(): KernelCaps {
    return { clarity: true, subtitleSwitch: true, hardwareDecode: true,
             bufferWindow: true, deinterlace: true };
  }

  /* Effective value: explicit override, else global default (D8).  Strings joined the value
   * domain with 3.5's customization keys (icons/text/colors); the native keys keep their own
   * types and the callers cast as they always did. */
  setting(key: string): number | boolean | string {
    const own = this.overrides.get(key);
    if (own !== undefined)
      return own;
    return globalDefault(key);
  }

  /* Explicit override — this instance only; never writes back to global (D8's one-way rule). */
  setSetting(key: string, value: number | boolean | string): void {
    this.overrides.set(key, value);
    this.applySetting(key, value);
    if (this.settingsCb)
      this.settingsCb(key, value);
  }

  /* The transitions.  Legal -> do it, notify.  Illegal -> return false, change nothing.
   * The native calls throw on failure; the error edge is taken HERE (the spec's "callback
   * carries distinguishable error info" — the reason string rides the event). */
  prepare(url: string, streamIndex?: number, options?: MediaOptions): boolean {
    if (this.state !== PlayerState.Idle)
      return false;
    try {
      if (this.handle !== 0) {
        native.prepareH(this.handle, url, streamIndex === undefined ? 0 : streamIndex, options);
      } else {
        /* The default instance is the one singleton the native default player allows. */
        if (!nativeOwner)
          nativeOwner = this;
        if (this !== nativeOwner) {
          this.toError('the default instance already has an owner — call bind() first for a per-instance core');
          return true;   /* the error edge IS a transition, so the call was not rejected */
        }
        native.prepare(url, streamIndex === undefined ? 0 : streamIndex, options);
      }
    } catch (e) {
      this.toError((e as Error).message);
      return true;
    }
    this.transition(PlayerState.Prepared);
    return true;
  }

  /* Task 6.3b: the non-blocking twin of prepare().  Returns as soon as native has the work;
   * the machine answers through onStateChange (Prepared) or onEvent ('error').  A caller that
   * wants the failure at the call site keeps prepare(). */
  prepareAsync(url: string, streamIndex?: number, options?: MediaOptions): boolean {
    if (this.state !== PlayerState.Idle)
      return false;
    try {
      if (this.handle !== 0) {
        native.prepareAsyncH(this.handle, url, streamIndex === undefined ? 0 : streamIndex, options);
      } else {
        if (!nativeOwner)
          nativeOwner = this;
        if (this !== nativeOwner) {
          this.toError('the default instance already has an owner — call bind() first for a per-instance core');
          return true;
        }
        native.prepareAsync(url, streamIndex === undefined ? 0 : streamIndex, options);
      }
    } catch (e) {
      this.toError((e as Error).message);
      return true;
    }
    this.transition(PlayerState.Preparing);
    return true;
  }

  play(): boolean {
    /* The spec's pause-then-play scenario: play from Paused is the resume edge. */
    if (this.state !== PlayerState.Prepared && this.state !== PlayerState.Paused)
      return false;
    if (this.state === PlayerState.Paused)
      return this.resume();
    try {
      if (this.handle !== 0)
        native.playH(this.handle);
      else
        native.play();
    } catch (e) {
      this.toError((e as Error).message);
      return true;
    }
    this.transition(PlayerState.Playing);
    return true;
  }

  pause(): boolean {
    if (this.state !== PlayerState.Playing)
      return false;
    if (this.handle !== 0)
      native.pauseH(this.handle);
    else
      native.pause();
    this.transition(PlayerState.Paused);
    return true;
  }

  resume(): boolean {
    if (this.state !== PlayerState.Paused)
      return false;
    if (this.handle !== 0)
      native.resumeH(this.handle);
    else
      native.resume();
    this.transition(PlayerState.Playing);
    return true;
  }

  stop(): boolean {
    if (this.state === PlayerState.Idle)
      return false;
    if (this.state === PlayerState.Preparing) {
      /* The open belongs to native's thread; all this call may do is ask it to give up.  The
       * machine moves to Stopped when that is confirmed ('open cancelled by the caller'), so a
       * stop() can never race the opener into a half-torn-down instance. */
      this.preparingStop = true;
      native.cancelPrepare(this.handle);
      return true;
    }
    if (this.handle !== 0) {
      native.stopH(this.handle);
    } else {
      native.stopVideo();
      if (this === nativeOwner)
        nativeOwner = null;
    }
    this.transition(PlayerState.Stopped);
    return true;
  }

  /* "The instance can be reset and then used again" — native holds no stopped-but-retained
   * state (stop tore it down), so reset is the machine's own edge back to Idle. */
  reset(): boolean {
    if (this.state !== PlayerState.Error && this.state !== PlayerState.Stopped &&
        this.state !== PlayerState.Completed)
      return false;
    this.preparingStop = false;   /* nothing left to intend once the machine is back at Idle */
    this.transition(PlayerState.Idle);
    return true;
  }

  /* ---- task 4.1 (D10): the surface lifecycle + the per-instance path ---- */

  bind(surfaceId: string, w: number, h: number): void {
    if (this.handle === 0)
      this.handle = native.createInstance();   /* the list scene's instances are registry ones */
    native.bindSurface(this.handle, surfaceId, w, h);
  }

  unbind(): void {
    if (this.state === PlayerState.Preparing) {
      /* The opener still owns the struct (it reads the renderer for the shot hook); the EGL
       * teardown must run on the thread that built the context, so it waits for the event. */
      this.unbindPending = true;
      native.cancelPrepare(this.handle);
      return;
    }
    if (this.handle !== 0)
      native.unbind(this.handle);   /* the render context does not survive; the instance does */
  }

  destroy(): void {
    if (this.state === PlayerState.Preparing) {
      this.destroyPending = true;
      native.cancelPrepare(this.handle);
      return;
    }
    if (this.handle !== 0) {
      native.destroyInstance(this.handle);   /* stop FIRST (the machine's own edges) */
      this.handle = 0;
    }
  }

  /* Task 5.1 (the unified surface, PlayerKernel): the direct verbs, handle-routed like
   * applySetting — the registry instances drive their own, the legacy default keeps the
   * legacy verbs.  The gesture layer's shape: fire-and-forget; the panel sees the result
   * through status. */
  seek(targetUs: number): void {
    if (this.handle !== 0)
      native.seekH(this.handle, targetUs);
    else if (this === nativeOwner)
      native.seekTo(targetUs);
  }

  setVolume(vol: number): void {
    if (this.handle !== 0)
      native.setVolumeH(this.handle, vol);
    else if (this === nativeOwner)
      native.setVolume(vol);
  }

  setSpeed(rate: number): void {
    if (this.handle !== 0)
      native.setSpeedH(this.handle, rate);
    else if (this === nativeOwner)
      native.setSpeed(rate);
  }

  /* The per-instance track and frame verbs — one handle, no globals.  The default instance
   * (handle 0) resolves to the legacy default player, so the single-instance callers keep
   * working through the same names. */
  selectAudioTrack(streamIndex: number): void {
    native.selectAudioTrackH(this.handle, streamIndex);
  }

  selectSubtitleTrack(streamIndex: number): void {
    native.selectSubtitleTrackH(this.handle, streamIndex);
  }

  screenshot(): Promise<ScreenshotResult> {
    return native.screenshot(this.handle);
  }

  /* The native event bridge hands events here (the NAPI tsfn lands them on the JS thread).
   * Only the instance that owns native takes them. */
  handleEvent(type: string, code: number, message: string,
              startUs: number, endUs: number): void {
    /* The dispatch already routed by handle (task 4.1); the nativeOwner check stays for the
     * legacy default (the single-instance rule that predates the registry). */
    if (this.handle === 0 && this !== nativeOwner)
      return;
    if (this.state === PlayerState.Preparing && type === 'prepared') {
      this.transition(PlayerState.Prepared);
      if (this.preparingStop) {   /* a stop() that lost the race against the open */
        this.preparingStop = false;
        this.stop();
      }
      this.settleDeferred();
    } else if (this.state === PlayerState.Preparing && type === 'error') {
      /* A cancelled open is the caller's own doing — it is a stop, not a failure. */
      if (message.indexOf('cancelled') >= 0) {
        this.preparingStop = false;
        this.transition(PlayerState.Stopped);
        this.settleDeferred();
      } else {
        this.toError(message);
      }
    }
    if (type === 'completed' && this.state === PlayerState.Playing) {
      this.transition(PlayerState.Completed);   /* the table's event edge */
    }
    if (this.eventCb)
      this.eventCb(type, code, message, startUs, endUs);
  }

  /* The asks that arrived during an open become real here — after the terminal event, when
   * native has handed the struct back.  Order is unbind then destroy, the same order the
   * disposal path uses. */
  private settleDeferred(): void {
    if (this.unbindPending) {
      this.unbindPending = false;
      if (this.handle !== 0)
        native.unbind(this.handle);
    }
    if (this.destroyPending) {
      this.destroyPending = false;
      if (this.handle !== 0) {
        native.destroyInstance(this.handle);
        this.handle = 0;
      }
    }
  }

  /* --- internals --- */

  private transition(to: PlayerState): void {
    hilog.info(DOMAIN, TAG, 'state %{public}s -> %{public}s', stateName(this.state), stateName(to));
    this.state = to;
    if (this.stateCb)
      this.stateCb(to);
  }

  private toError(reason: string): void {
    this.state = PlayerState.Error;
    if (this.stateCb)
      this.stateCb(PlayerState.Error);
    if (this.eventCb)
      this.eventCb('error', -1, reason, 0, 0);   /* the distinguishable info the spec wants */
  }

  /* Propagation lands here (setGlobalDefault walked us): only called for NON-overridden
   * items — an override is exactly the thing the global change must not touch. */
  applyGlobalDefault(key: string, value: number | boolean | string): void {
    if (this.overrides.has(key))
      return;
    this.applySetting(key, value);
    if (this.settingsCb)
      this.settingsCb(key, value);
  }

  /* Apply to native where a primitive exists — task 4.2 routes this by handle: the registry's
   * instances apply their own settings (the spec's 实例设置互不覆盖), the legacy default (the
   * nativeOwner, handle 0) keeps the legacy verbs.  renderMode stays nativeOwner-only (no
   * per-instance mode verb yet; the spec's isolation scenario is speed).  The rest are stored;
   * the pipeline that consumes them is 2.8's (header note). */
  private applySetting(key: string, value: number | boolean | string): void {
    if (key === 'speed' && this.state !== PlayerState.Idle) {
      if (this.handle !== 0)
        native.setSpeedH(this.handle, value as number);
      else if (this === nativeOwner)
        native.setSpeed(value as number);
    }
    if (key === 'renderMode' && this === nativeOwner)
      native.setMode(value as number);
  }
}

/* Wire the native event bridge to the registry — one JS callback, dispatched to the owner.
 * Called once at module load; the demo and the tests both get events through it.  Guarded:
 * a module-load throw would take the whole HAR import down with it, and a device without the
 * bridge is a degraded player, not a broken import. */
try {
  native.setEventCallback((ev: NativePlayerEvent) => {
    /* Task 4.1 (D10): route by instance.  The bridge is one JS callback for the whole process
     * (D7); each event names the instance it belongs to (0 = the legacy default). */
    for (const inst of liveInstances)
      if (inst.handle === ev.instance)
        inst.handleEvent(ev.type, ev.code, ev.message, ev.start_us, ev.end_us);
  });
} catch (e) {
  hilog.warn(DOMAIN, TAG, 'event bridge not wired: %{public}s', (e as Error).message);
}
