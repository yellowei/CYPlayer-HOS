/*
 * Fullscreen helper for the demo pages (2026-12-22).
 *
 * The library's fullscreen contract (ui-layer, D11): the HOST owns the transition when it
 * supplies PlayerView's onFullscreen callback — the panel only reports the click (and mirrors
 * the intent into its lock rail); landscape IS fullscreen, portrait is back.  Every demo page
 * shares this one orientation call so the three-line window hop is not copied four times.
 */
import { window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0xC123;
const TAG = 'cyplayer-demo';

/** Ask the window for the orientation that goes with the fullscreen state. */
export function setFullscreenOrientation(ctx: common.UIAbilityContext | undefined, on: boolean): void {
  if (!ctx)
    return;
  window.getLastWindow(ctx).then((w: window.Window) => {
    w.setPreferredOrientation(on ? window.Orientation.LANDSCAPE : window.Orientation.PORTRAIT)
      .catch((e: BusinessError) => {
        hilog.warn(DOMAIN, TAG, 'setPreferredOrientation failed: %{public}s', e.message);
      });
  }).catch((e: BusinessError) => {
    hilog.warn(DOMAIN, TAG, 'getLastWindow failed: %{public}s', e.message);
  });
}