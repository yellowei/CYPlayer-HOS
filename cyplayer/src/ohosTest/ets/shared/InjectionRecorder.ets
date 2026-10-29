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

export interface Injected {
  seek: number[];          /* the targets, in the order they fired */
  volume: number[];
  brightness: number[];
  taps: number;
  doubleTaps: number;
  bpTiers: string[];       /* task 3.4: the tier names the page's observer pushed, in order */
  bpMarker: MarkerPos;     /* task 3.4: the marker's PHYSICAL center in px — it moves with the
                            * window (rotation swaps the display, resize shrinks it), so the test
                            * reads it fresh before every injection instead of computing it */
}

export interface MarkerPos {
  x: number;
  y: number;
}

export const recorder: Injected = { seek: [], volume: [], brightness: [], taps: 0, doubleTaps: 0,
  bpTiers: [], bpMarker: { x: 0, y: 0 } };

export function resetRecorder(): void {
  recorder.seek = [];
  recorder.volume = [];
  recorder.brightness = [];
  recorder.taps = 0;
  recorder.doubleTaps = 0;
  recorder.bpTiers = [];
  /* bpMarker is NOT reset — the page owns it and it is the window's truth, not test state. */
}
