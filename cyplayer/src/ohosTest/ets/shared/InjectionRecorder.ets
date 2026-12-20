/*
 * The gesture-injection test's recorder — shared between the test page (which wires the
 * GestureModel's verbs to it) and the test (which injects real gestures and reads what the
 * verbs recorded).  Same process, so a module-level object is enough; no bridge, no file.
 *
 * This is the wiring test: GestureLayer.test.ets already proves the MODEL on the spec's
 * scenarios; what lives here proves the @Component — that an injected ArkUI gesture actually
 * reaches the model's verbs (the task line's 含自动化手势注入测试).  The injection primitive
 * is uitest via the delegator's shell — the same one the unlock triple uses on this emulator.
 */

import { deviceInfo } from '@kit.BasicServicesKit';

export interface Injected {
  seek: number[];          /* the targets, in the order they fired */
  volume: number[];
  brightness: number[];
  taps: number;
  doubleTaps: number;
  panelActivity: number;   /* refine-player-ux 3.4 (D-ux5): re-arms the panel without toggling —
                            * the counter answers the framework question for the ledger: did
                            * ArkUI deliver the single-tap path under a double-click (if so,
                            * panelActivity > 0 while taps stays 0) */
  speeds: number[];        /* refine-player-ux 3.2: the rates the verbs saw — the long-press
                            * boost and the 1x restore */
  bpTiers: string[];       /* task 3.4: the tier names the page's observer pushed, in order */
  listReady: boolean;      /* task 4.1: the page's LazyForEach stage is mounted + measured */
  lifecycleRssKb: number;  /* task 4.1: one full instance lifecycle's steady RSS delta, measured
                            * by the page (create→bind→prepare→play→stop→unbind→destroy) — the
                            * ceiling the 100-cycle test's RSS growth must not exceed */
  bpMarker: MarkerPos;     /* task 3.4: the marker's PHYSICAL center in px — it moves with the
                            * window (rotation swaps the display, resize shrinks it), so the test
                            * reads it fresh before every injection instead of computing it */
  scrollCmd: ((dir: string) => void) | null;  /* task 4.1: the page registers its List scroller
                            * here and the test calls it — shell-free recycle driving (the
                            * delegator's spawns contaminate the counters under test) */
  testSurfaces: TestSurfaces;  /* task 4.2: three tiny surfaces the page reports on onLoad —
                            * the test is the integrator (its own PlayerCores bind here); the
                            * page is just the surface provider */
}

export interface TestSurfaces {
  a: SurfaceRef;
  b: SurfaceRef;
  rebind: SurfaceRef;
  shot: SurfaceRef;   /* task 5.5: the screenshot test's surface — the frame's native size
                       * (320x240), so the GL readback answers at 1:1 and byte-compares
                       * against the reference tool's extracted frame */
}

export interface SurfaceRef {
  id: string;
  w: number;
  h: number;
}

export interface MarkerPos {
  x: number;
  y: number;
}

export const recorder: Injected = { seek: [], volume: [], brightness: [], taps: 0, doubleTaps: 0,
  panelActivity: 0, speeds: [],
  bpTiers: [], bpMarker: { x: 0, y: 0 }, listReady: false, lifecycleRssKb: -1, scrollCmd: null,
  testSurfaces: { a: { id: '', w: 0, h: 0 }, b: { id: '', w: 0, h: 0 },
                  rebind: { id: '', w: 0, h: 0 }, shot: { id: '', w: 0, h: 0 } } };

export function resetRecorder(): void {
  recorder.seek = [];
  recorder.volume = [];
  recorder.brightness = [];
  recorder.taps = 0;
  recorder.doubleTaps = 0;
  recorder.panelActivity = 0;
  recorder.speeds = [];
  recorder.bpTiers = [];
  /* bpMarker / listReady / lifecycleRssKb / scrollCmd / testSurfaces are NOT reset — the page
   * owns them and they are the stage's truth, not test state. */
}

/* Task 6.2: the device branch the ledger tests share.  The emulator reports productModel
 * 'emulator' (measured 2026-11-02); a real device reports its model (the run's is DEL-AL20).
 * The clauses this switches are the integration doc's device-pending ledger — the emulator's
 * floors (the LMK watermark, the RSS reclaim noise, the audio clock, the GL context ceiling,
 * the Sonic bypass) are instrument limits, and the assertions they gate are the device's. */
export function onDevice(): boolean {
  return deviceInfo.productModel !== 'emulator';
}
