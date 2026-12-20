/*
 * The public surface, pinned (sdk-consumer review, 2026-12-05).
 *
 * Task 3.2's acceptance was "the export list equals the documented table", checked by eye.
 * A promise surface cannot be kept by eye: this test reads the module namespace and compares
 * it, name for name, against the list below — the same list `docs/integration.md` publishes.
 *
 * Why a hard-coded list instead of reading the doc: a test that parses the doc passes when
 * both drift together.  When a name moves in or out on purpose, this list and the doc's table
 * change in the same commit, and that diff is the review.
 *
 * Type-only exports (interfaces, type aliases) are erased at runtime and cannot appear here;
 * what a consumer can call is what this covers.
 */
import { describe, it, expect } from '@ohos/hypium';
import * as sdk from '../../../../Index';

/* docs/integration.md's six tables, flattened.  Keep the order the doc uses. */
const EXPECTED: string[] = [
  /* 播放核心与控制 */
  'PlayerCore', 'PlayerState', 'stateName', 'getGlobalDefaults', 'setGlobalDefault', 'redactUrl',
  /* split-cyffmpeg-engine (D2): the pure machine + settings hooks the engine package consumes
   * cross-package (kernel B runs the same transition table from cyffmpeg). */
  'PlaybackMachine', 'globalDefault', 'onGlobalDefaultChange',
  /* 实例与表面 */
  'createInstance', 'bindSurface', 'unbind', 'rendererCount', 'instanceStatus',
  /* 单实例渲染动词 */
  'registerXComponent', 'playVideo', 'stopVideo', 'setMode',
  'RENDER_MODE_LETTERBOX', 'RENDER_MODE_CROPFILL', 'RENDER_MODE_STRETCH',
  'setSpeed', 'setVolume', 'seekTo', 'selectAudioTrack', 'selectSubtitleTrack',
  'playbackStatus', 'setRenderFlip', 'setRgbFallbackCallback', 'screenshot',
  /* UI 组件与模型 */
  'PlayerView', 'PlayerViewController',
  'ControlPanel', 'PanelModel',
  'GestureLayer', 'GestureModel',
  'MenuPanel', 'MenuModel',
  'LoadingIndicator', 'LoadingModel', 'resolveUi', 'uiDefault', 'setUiDefault', 'isUiKey', 'UI_KEYS',
  /* refine-player-ux 2.1 (D-ux3) exported it without this list moving in the same commit — the
   * player-ui-design 6.2 full-suite regression caught it (extra:[formatTimeUs]).  Pinned now;
   * the doc's table row landed in the same commit, which is the review this header asks for. */
  'formatTimeUs',
  'SubtitleView', 'SubtitleModel',
  'BreakpointTracker', 'breakpointForWidth', 'layoutFor', 'controlRowMinWidthVp',
  'BP_BOUNDARIES', 'BP_TIER_MIN', 'attachBreakpoint',
  'VisibilityModel',
  /* 媒体信息与诊断 */
  'probeStreams', 'subtitleEvents', 'avVersion', 'depsReport', 'clocks', 'smbProbe',
  /* 内核适配 */
  'AVPlayerCore',
  /* split-cyffmpeg-engine (D4): the kernel registry — a consumer picks the kernel; the engine
   * package self-registers its factory on load. */
  'registerKernel', 'resolveKernel', 'isKernelRegistered',
];

export default function publicSurfaceTest() {
  describe('PublicSurface', () => {
    it('exports_exactly_the_documented_list', 0, () => {
      const actual: string[] = Object.keys(sdk as Object).sort();
      const expected: string[] = EXPECTED.slice().sort();
      const extra: string[] = actual.filter((k: string) => expected.indexOf(k) < 0);
      const missing: string[] = expected.filter((k: string) => actual.indexOf(k) < 0);
      /* The two lists go into the failure message: an unexpected export is a promise nobody
       * meant to make, a missing one is a broken consumer. */
      expect('extra:[' + extra.join(',') + '] missing:[' + missing.join(',') + ']').assertEqual('extra:[] missing:[]');
      expect(actual.length).assertEqual(expected.length);
    })

    it('the_command_line_escape_hatch_stays_internal', 0, () => {
      /* Moved out 2026-12-05: arbitrary argv is not a promise a HAR can keep.  If it ever
       * reappears here, this is the line that says no. */
      expect(Object.keys(sdk as Object).indexOf('ffmpegCommand')).assertEqual(-1);
      expect(Object.keys(sdk as Object).indexOf('decodeStream')).assertEqual(-1);
      expect(Object.keys(sdk as Object).indexOf('setForceFallback')).assertEqual(-1);
    })
  });
}
