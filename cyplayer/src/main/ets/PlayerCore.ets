/*
 * Task 2.7 — the ArkTS state machine, the event bridge consumer, and the settings model.
 *
 * D9 put the machine HERE (pure logic, cheap to test — the source project's 4700-line decoder
 * had zero test coverage on exactly this); native only opens, starts, pauses, stops, and
 * reports.  D8 replaced the source's process-level singleton with per-instance settings +
 * global defaults, propagation strictly one-way: global -> instance.
 *
 * Task 3.1 (split-cyffmpeg-engine, D2): the PURE half of the machine — the state vocabulary,
 * the settings model, the transition table's decisions — now lives in PlaybackMachine.ets
 * (no native imports; kernel B's adapter in cyffmpeg consumes the same decisions).  What
 * stays here is the native orchestration around it: handle routing, the event bridge, the
 * deferred asks, the propagation walk over the live-instance registry.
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
 * them — the playback loop does not run decode.c's window yet, and saying otherwise would be a
 * comment lying in the code.
 *
 * Thread contract (settings-api): callbacks land on the JS thread — on HarmonyOS that is what
 * the threadsafe function delivers them on (D7).  Callers must not assume main-thread-only.
 */
import native from 'libcyffmpeg.so';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  PlaybackMachine, PlayerState, stateName, PlayerSettings, ScreenshotResult, MediaOptions,
  redactUrl, getGlobalDefaults, globalDefault, setGlobalDefault, onGlobalDefaultChange,
} from './PlaybackMachine';
import { PlayerKernel, KernelCaps, PlaybackStatus } from './PlayerKernel';

/* The moved public names are re-exported here so the import paths do not move: Index.ets,
 * PlayerKernel.ets, AVPlayerCore.ets and the ohosTest suites keep importing them from
 * PlayerCore.  The task-3.1 extraction moved the DEFINITIONS, not the paths. */
export {
  PlayerState, stateName, PlayerSettings, ScreenshotResult, MediaOptions, redactUrl,
  getGlobalDefaults, globalDefault, setGlobalDefault,
};

const DOMAIN = 0xC123;
const TAG = 'cyplayer';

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

/* The live-instance registry the propagation walks.  Module-level like the source project's
 * singleton it replaces — but for DEFAULTS only; per-instance state lives on the instance.
 * (Since task 3.1 the propagation itself runs through PlaybackMachine's listeners; this walk
 * stays here because the registry — and who owns native — is PlayerCore's business.) */
const liveInstances: PlayerCore[] = [];

/* Which PlayerCore owns native right now (single instance until 2.8).  The native event
 * bridge is global; the event belongs to whoever is driving. */
let nativeOwner: PlayerCore | null = null;

export class PlayerCore implements PlayerKernel {
  /* Task 4.1 (D10): 0 = the legacy default path (the single-instance rule that predates the
   * registry — the existing tests and the demo live here); 1+ = a registry instance, allocated
   * on first bind.  The instance lives independently of any surface — bind/unbind below. */
  handle: number = 0;
  /* Task 3.1: the pure machine (state + overrides + transition decisions) — see
   * PlaybackMachine.ets.  The guards are its can*() methods; the transitions are its setState. */
  private machine: PlaybackMachine = new PlaybackMachine();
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
    /* D8's one-way propagation reaches this instance through the machine's listener list. */
    onGlobalDefaultChange((key: string, value: number | boolean | string) =>
      this.applyGlobalDefault(key, value));
  }

  /* D9's cheap insurance: the callbacks the spec's scenarios assert on. */
  onStateChange(cb: (s: PlayerState) => void): void { this.stateCb = cb; }
  /* Task 3.6 grew the two timing params (the subtitle window — the display needs to know when
   * to unshow).  Callers that only care about the first three still assign. */
  onEvent(cb: (type: string, code: number, message: string,
             startUs: number, endUs: number) => void): void { this.eventCb = cb; }
  onSettingsChange(cb: (key: string, value: number | boolean | string) => void): void { this.settingsCb = cb; }

  getState(): PlayerState { return this.machine.getState(); }

  /* Task 3.2 (D5): the status snapshot — handle-routed like the direct verbs.  The panel
   * reads position/buffered/duration through here instead of the .so (PlayerView's rewiring
   * lands with 3.4; the method is the surface). */
  status(): PlaybackStatus {
    /* fix-4k-hevc-playback D2: the legacy kernel-B shape carries the counters too — it is
     * not on the default resolution path, but it must not keep dropping the fields. */
    if (this.handle !== 0) {
      const s = native.statusH(this.handle);
      return { position_us: s.position_us, buffered_us: s.buffered_us, duration_us: s.duration_us,
               frames_drawn: s.frames_drawn, frames_dropped: s.frames_dropped };
    }
    const s = native.playbackStatus();
    return { position_us: s.position_us, buffered_us: s.buffered_us, duration_us: s.duration_us,
             frames_drawn: s.frames_drawn, frames_dropped: s.frames_dropped };
  }

  /* Task 5.2 (the panel gate's answer): kernel B serves the settings API it has always
   * served — the header states which items apply where; nothing hides on this kernel. */
  capabilities(): KernelCaps {
    return { clarity: true, subtitleSwitch: true, hardwareDecode: true,
             bufferWindow: true, deinterlace: true };
  }

  /* Effective value: explicit override, else global default (D8) — the machine resolves it. */
  setting(key: string): number | boolean | string {
    return this.machine.setting(key);
  }

  /* Explicit override — this instance only; never writes back to global (D8's one-way rule). */
  setSetting(key: string, value: number | boolean | string): void {
    this.machine.setOverride(key, value);
    this.applySetting(key, value);
    if (this.settingsCb)
      this.settingsCb(key, value);
  }

  /* The transitions.  Legal -> do it, notify.  Illegal -> return false, change nothing.
   * The native calls throw on failure; the error edge is taken HERE (the spec's "callback
   * carries distinguishable error info" — the reason string rides the event). */
  prepare(url: string, streamIndex?: number, options?: MediaOptions): boolean {
    if (!this.machine.canPrepare())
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
    if (!this.machine.canPrepare())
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
    if (!this.machine.canPlay())
      return false;
    if (this.machine.getState() === PlayerState.Paused)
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
    if (!this.machine.canPause())
      return false;
    if (this.handle !== 0)
      native.pauseH(this.handle);
    else
      native.pause();
    this.transition(PlayerState.Paused);
    return true;
  }

  resume(): boolean {
    if (!this.machine.canResume())
      return false;
    if (this.handle !== 0)
      native.resumeH(this.handle);
    else
      native.resume();
    this.transition(PlayerState.Playing);
    return true;
  }

  stop(): boolean {
    if (!this.machine.canStop())
      return false;
    if (this.machine.getState() === PlayerState.Preparing) {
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
    if (!this.machine.canReset())
      return false;
    this.preparingStop = false;   /* nothing left to intend once the machine is back at Idle */
    this.transition(PlayerState.Idle);
    return true;
  }

  /* ---- task 4.1 (D10): the surface lifecycle + the per-instance path ---- */

  bind(surfaceId: string, w: number, h: number): void {
    /* Task 3.2 (D5): registerXComponent folds into bind — the GL surface registration is part
     * of binding, not a separate step the caller must remember (the caller used to call the
     * .so directly before bind; 3.4 retires that call). */
    native.registerXComponent(surfaceId, w, h);
    if (this.handle === 0)
      this.handle = native.createInstance();   /* the list scene's instances are registry ones */
    native.bindSurface(this.handle, surfaceId, w, h);
  }

  /* Surface resize (2026-12-22): route by handle — a registry instance refits its own renderer;
   * the legacy default (handle 0) refits slot 0 (the registerXComponent path). */
  resizeSurface(w: number, h: number): void {
    native.resizeSurface(this.handle, w, h);
  }

  unbind(): void {
    if (this.machine.getState() === PlayerState.Preparing) {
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
    if (this.machine.getState() === PlayerState.Preparing) {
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

  /* Task 3.2 (D5): the RGB fallback sink — kernel B's render path hands PixelMap frames here
   * when EGL/GLES is unavailable.  Native's setRgbFallbackCallback takes no handle (the sink
   * is process-global), so this passes through; the instance number in the callback tells the
   * receiver which frame it got. */
  setFallbackFrameCallback(cb: (buffer: ArrayBuffer, width: number, height: number,
                               stride: number, instance: number) => void): void {
    native.setRgbFallbackCallback(cb);
  }

  /* The native event bridge hands events here (the NAPI tsfn lands them on the JS thread).
   * Only the instance that owns native takes them. */
  handleEvent(type: string, code: number, message: string,
              startUs: number, endUs: number): void {
    /* The dispatch already routed by handle (task 4.1); the nativeOwner check stays for the
     * legacy default (the single-instance rule that predates the registry). */
    if (this.handle === 0 && this !== nativeOwner)
      return;
    if (this.machine.getState() === PlayerState.Preparing && type === 'prepared') {
      this.transition(PlayerState.Prepared);
      if (this.preparingStop) {   /* a stop() that lost the race against the open */
        this.preparingStop = false;
        this.stop();
      }
      this.settleDeferred();
    } else if (this.machine.getState() === PlayerState.Preparing && type === 'error') {
      /* A cancelled open is the caller's own doing — it is a stop, not a failure. */
      if (message.indexOf('cancelled') >= 0) {
        this.preparingStop = false;
        this.transition(PlayerState.Stopped);
        this.settleDeferred();
      } else {
        this.toError(message);
      }
    }
    if (type === 'completed' && this.machine.getState() === PlayerState.Playing) {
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
    hilog.info(DOMAIN, TAG, 'state %{public}s -> %{public}s', stateName(this.machine.getState()), stateName(to));
    this.machine.setState(to);
    if (this.stateCb)
      this.stateCb(to);
  }

  private toError(reason: string): void {
    this.machine.setState(PlayerState.Error);
    if (this.stateCb)
      this.stateCb(PlayerState.Error);
    if (this.eventCb)
      this.eventCb('error', -1, reason, 0, 0);   /* the distinguishable info the spec wants */
  }

  /* Propagation lands here (setGlobalDefault walked us): only called for NON-overridden
   * items — an override is exactly the thing the global change must not touch. */
  applyGlobalDefault(key: string, value: number | boolean | string): void {
    if (this.machine.hasOverride(key))
      return;
    this.applySetting(key, value);
    if (this.settingsCb)
      this.settingsCb(key, value);
  }

  /* Apply to native where a primitive exists — task 4.2 routes this by handle: the registry's
   * instances apply their own settings (the spec's 实例设置互不覆盖), the legacy default (the
   * nativeOwner, handle 0) keeps the legacy verbs.  The rest are stored; the pipeline that
   * consumes them is 2.8's (header note). */
  private applySetting(key: string, value: number | boolean | string): void {
    if (key === 'speed' && this.machine.getState() !== PlayerState.Idle) {
      if (this.handle !== 0)
        native.setSpeedH(this.handle, value as number);
      else if (this === nativeOwner)
        native.setSpeed(value as number);
    }
    /* Task 4.4 (D-ux7): the mode gate was nativeOwner-only because mode lived on the renderer
     * (xcomp's slot 0) and only the owner could reach it.  A registry instance now has its own
     * mode verb: the override is written HERE (machine.setOverride in setSetting — the
     * instance's own field) and native.setModeH scopes the change to this instance's handle
     * (the native field survives unbind; bind re-feeds the renderer).  The owner keeps the
     * legacy verb; a handle-0 non-owner stores the override and applies it when it owns. */
    if (key === 'renderMode') {
      if (this.handle !== 0)
        native.setModeH(this.handle, value as number);
      else if (this === nativeOwner)
        native.setMode(value as number);
    }
    /* Task 3.2 (D5): renderFlip rides the settings channel — the V-flip is a surface fact the
     * kernel applies per handle (the emulator's GL stack draws the quad upside down; real
     * devices do not — PlayerView's header states the platform fact). */
    if (key === 'renderFlip')
      native.setRenderFlip(this.handle, value as boolean);
    /* The hardwareDecode preference (D6) — routed by handle like renderFlip.  Prepare-time:
     * native opens (or skips) the hardware session at the next prepare from this preference. */
    if (key === 'hardwareDecode')
      native.setHwDecodeH(this.handle, value as boolean);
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
