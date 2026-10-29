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
}

export const recorder: Injected = { seek: [], volume: [], brightness: [], taps: 0, doubleTaps: 0 };

export function resetRecorder(): void {
  recorder.seek = [];
  recorder.volume = [];
  recorder.brightness = [];
  recorder.taps = 0;
  recorder.doubleTaps = 0;
}
