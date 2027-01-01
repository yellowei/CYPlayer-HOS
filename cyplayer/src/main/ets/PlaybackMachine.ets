/*
 * Task 3.1 (split-cyffmpeg-engine, design D2) — the player's pure-logic core, lifted out of
 * PlayerCore.ets: the state vocabulary, the settings model (D8), and the transition table's
 * decisions (D9).  This file imports NOTHING native — the kernels consume these decisions
 * and apply the side effects (native calls, callbacks), so the table lives in one place and
 * cannot drift between kernels.
 *
 * THE TRANSITION TABLE is the executable half of PlayerCore.ets's header: the legal edges
 * are the can*() guards below; everything else is rejected (return false, no state change,
 * no callback — the spec's "rejects illegal transitions").  The machine decides; the kernel
 * acts.
 */
import { isUiKey, uiDefault, setUiDefault } from './UiSettings';

export enum PlayerState {
  Idle = 0, Prepared, Playing, Paused, Completed, Error, Stopped,
  /* Task 6.3b: the open runs on native's own thread — this is the state the machine sits in
   * while it waits for the "prepared"/"error" event.  Appended (not inserted) so the six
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
 * pipeline runs with: speed 1.0, letterbox, no window ceiling (0/0 = the baseline-matching
 * run's setting — decode.h), HARDWARE decode (the main path since fix-4k-hevc-playback —
 * eligible H.264/H.265 4:2:0 take libcyhwdecode, the rest fall back to software), no
 * deinterlace. */
export interface PlayerSettings {
  speed: number;            /* [0.5, 2.0] — the settings discussion's range */
  renderMode: number;       /* the HAR's RENDER_MODE_* */
  bufferMinS: number;       /* seconds; 0/0 = no ceiling */
  bufferMaxS: number;
  hardwareDecode: boolean;  /* h264/h265 only (D6); kernel B routes it to native.setHwDecodeH —
                             * a PREPARE-TIME preference (true = hardware main path, false =
                             * force software), applied on the next prepare */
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

/* The global defaults object (D8).  setGlobalDefault propagates to live instances'
 * NON-overridden items immediately; an instance's explicit override never leaks here and
 * never writes back — the propagation is one-way, global -> instance, full stop. */
const globalDefaults: PlayerSettings = {
  speed: 1.0,
  renderMode: 0,          /* RENDER_MODE_LETTERBOX */
  bufferMinS: 0,
  bufferMaxS: 0,
  hardwareDecode: true,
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

/* The global default for one key, read through the switch rather than a Record cast —
 * ArkTS treats interfaces nominally, and a cast to Record<string, ...> is the kind of thing
 * that compiles today and argues tomorrow. */
export function globalDefault(key: string): number | boolean | string {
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

type GlobalDefaultListener = (key: string, value: number | boolean | string) => void;

/* Kernels register here in their constructor: setGlobalDefault's propagation reaches every
 * live instance through these listeners — D8's one-way walk (global -> instance), with the
 * instance registry's own walk staying where the registry lives (PlayerCore.ets). */
const globalListeners: GlobalDefaultListener[] = [];

export function onGlobalDefaultChange(cb: GlobalDefaultListener): void {
  globalListeners.push(cb);
}

export function setGlobalDefault(key: string, value: number | boolean | string): void {
  if (setUiDefault(key, value)) {
    for (const listener of globalListeners)
      listener(key, value);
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
  for (const listener of globalListeners)
    listener(key, value);
}

/* The per-instance machine: state + overrides + the transition table's decisions.  Pure —
 * no native, no callbacks; the kernel owns those and asks the machine what is legal and what
 * comes next.  FfmpegKernel (cyffmpeg) and PlayerCore (the legacy kernel-B shape, until the
 * group-3 rewiring replaces it) both run on this. */
export class PlaybackMachine {
  private state: PlayerState = PlayerState.Idle;
  private overrides: Map<string, number | boolean | string> = new Map();

  getState(): PlayerState { return this.state; }
  setState(s: PlayerState): void { this.state = s; }

  /* The transition table's decisions (D9) — pure guards; the kernel applies side effects.
   * Rejection rule: an illegal call returns false, changes nothing, fires no callback. */
  canPrepare(): boolean { return this.state === PlayerState.Idle; }
  canPlay(): boolean {
    return this.state === PlayerState.Prepared || this.state === PlayerState.Paused;
  }
  canPause(): boolean { return this.state === PlayerState.Playing; }
  canResume(): boolean { return this.state === PlayerState.Paused; }
  canStop(): boolean { return this.state !== PlayerState.Idle; }
  canReset(): boolean {
    return this.state === PlayerState.Error || this.state === PlayerState.Stopped ||
           this.state === PlayerState.Completed;
  }

  /* Effective value: explicit override, else global default (D8). */
  setting(key: string): number | boolean | string {
    const own = this.overrides.get(key);
    if (own !== undefined)
      return own;
    return globalDefault(key);
  }

  /* Explicit override — this instance only; never writes back to global (D8's one-way rule). */
  setOverride(key: string, value: number | boolean | string): void {
    this.overrides.set(key, value);
  }

  hasOverride(key: string): boolean { return this.overrides.has(key); }
}
