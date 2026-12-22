/*
 * Task 3.5 — the settings-api spec's 可定制项 list as a pure model, and the resolve layer the
 * components read.  The same split as everything else in the UI layer: this file imports
 * nothing, so ohosTest drives it directly; the components consume what resolveUi answers.
 *
 * THE DEFAULTS ARE THE SHIPPED LOOK, verbatim — every value below is what the committed
 * components already draw (ControlPanel's glyphs, the progress bar's three colors and 4 vp
 * thickness, the gesture feedback label's 14 vp white text).  That is the contract the test
 * asserts: set nothing, the UI presents exactly as before; set an icon/color/font, it presents
 * the custom value (the task line's 验证：设置自定义图标/颜色后 UI 呈现一致).
 *
 * THE KEY LIST is the spec's, and it is a MINIMUM list: the nine button icons (返回/播放/暂停/
 * 重播/全屏/锁定/解锁/预览/更多), the replay button's text + font size, the progress bar's
 * track/played/buffered colors + thickness, the slider icon, the loading indicator color, the
 * progress-gesture switch.  The screenshot entry is the panel's own glyph (the panel spec names
 * the entry, the settings list does not name its icon — no key invented here).  The feedback
 * label's font size + color are the ui-layer 加载与提示 requirement's "样式可经设置 API 定制"
 * landing — that requirement names the customization, this is where it lives.
 *
 * refine-player-ux (1.1) grew three interaction keys on the same four switch sites: 长按倍速值
 * (longPressSpeed, default 2×), 双击快进/快退步长 (doubleTapStep, seconds, default 10) and
 * 暂停期间面板不自动隐藏开关 (panelStayOnPause, default on) — the settings-api delta's list.
 *
 * WHICH KEYS HAVE BUTTONS TODAY: eight of the nine — the panel has all but 预览 (preview),
 * whose button is the list scenes' (M4); the key resolves now and its button lands there.
 * The lock/unlock icons ride the panel's lock button (the 锁屏 requirement's UI; the lock STATE
 * is GestureModel's, landed in 3.2 — the button is what 3.5 adds).
 *
 * THE MECHANISM is PlayerCore's (D8): per-instance overrides + global defaults, propagation
 * strictly one-way.  The value type widens to string for these keys (icons/text/colors are
 * strings; sizes are numbers; the gesture switch is boolean) — PlayerCore's setSetting/
 * setting/globalDefault switches grew the new keys; the mechanism itself is unchanged and the
 * Settings test's shape extends to string values in UiSettings.test.ets.
 */

/* The effective style a component draws with — every field resolved (default when unset). */
export interface UiStyle {
  iconBack: string;
  iconPlay: string;
  iconPause: string;
  iconReplay: string;
  iconFullscreen: string;
  iconLock: string;
  iconUnlock: string;
  iconPreview: string;      /* the key resolves now; the button lands with M4's list scenes */
  iconMore: string;
  iconCast: string;         /* player-ui-polish 1.5: the cast entry's key (was a hardcoded 📶) */
  iconScreenshot: string;   /* player-ui-polish 1.5: the screenshot entry's key (was a hardcoded ◉) */
  replayText: string;       /* '' = glyph only (the shipped look); custom text = the label */
  replayFontSize: number;
  progressTrackColor: string;
  progressPlayedColor: string;
  progressBufferedColor: string;
  progressThickness: number;
  sliderIcon: string;       /* '' = the platform thumb (the shipped look) */
  loadingColor: string;
  feedbackFontSize: number;
  feedbackColor: string;
  progressGesture: boolean; /* the 进度手势开关 — the gate's default answer for 'seek' */
  longPressSpeed: number;   /* 长按倍速值（×）— the speed a long press applies (refine-player-ux D-ux6) */
  doubleTapStep: number;    /* 双击快进/快退步长（秒）— how far a zone double-tap seeks (D-ux5) */
  panelStayOnPause: boolean; /* 暂停期间面板不自动隐藏开关 — PanelModel's sticky-while-paused switch (D-ux4) */
  accentColor: string;      /* player-ui-design D-design1: the theme accent — knob, played bar, active chip, center play */
  panelBg: string;          /* the sheet/panel background (the design's dark panel #171a22) */
  chipBg: string;           /* chip/tab background (semi-transparent white) */
  activeBg: string;         /* the active/selected chip background (accent at ~18%) */
}

/* The shipped look — the defaults ARE the committed components' values (see the header).
 * Mutable: setGlobalDefault walks the UI keys through setUiDefault (D8's global table).
 * player-ui-polish 1.5 (D2): the icon* defaults are now '' — the "empty = built-in vector"
 * convention (StyleIcon renders the ic_cy_* SVG; a non-empty host string still renders as
 * glyph text, the pre-polish customization path).  The old glyph defaults (‹ ▶ ⏸ …) moved
 * from here into the vector set; a host wanting them back passes them explicitly. */
const uiDefaults: UiStyle = {
  iconBack: '',
  iconPlay: '',
  iconPause: '',
  iconReplay: '',
  iconFullscreen: '',
  iconLock: '',
  iconUnlock: '',
  iconPreview: '',
  iconMore: '',
  iconCast: '',
  iconScreenshot: '',
  replayText: '',
  replayFontSize: 28,
  progressTrackColor: '#40FFFFFF',
  progressPlayedColor: '#FFFFFF',
  progressBufferedColor: '#80FFFFFF',
  progressThickness: 6,   /* refine-player-ux 2.3: the drag-target bar is thicker AND rounded
                          * (the component's borderRadius halves it); 4 vp was the pre-2.3 look */
  sliderIcon: '',
  loadingColor: '#FFFFFF',
  feedbackFontSize: 14,
  feedbackColor: '#FFFFFF',
  progressGesture: true,
  longPressSpeed: 2,
  doubleTapStep: 10,
  panelStayOnPause: true,
  /* player-ui-design D-design1: the theme defaults ARE the design稿's values — an unwired host
   * ships the design look.  accent #3ddc97; sheet bg rgba(23,26,34,.82) = #D1171A22; chip
   * rgba(255,255,255,.08) = #14FFFFFF; active chip rgba(61,220,151,.18) = #2E3DDC97. */
  accentColor: '#3ddc97',
  panelBg: '#D1171A22',
  chipBg: '#14FFFFFF',
  activeBg: '#2E3DDC97',
};

/* The keys this layer owns (PlayerCore's switches route these to the string-capable path). */
export const UI_KEYS: string[] = [
  'iconBack', 'iconPlay', 'iconPause', 'iconReplay', 'iconFullscreen', 'iconLock',
  'iconUnlock', 'iconPreview', 'iconMore', 'iconCast', 'iconScreenshot',
  'replayText', 'replayFontSize',
  'progressTrackColor', 'progressPlayedColor', 'progressBufferedColor', 'progressThickness',
  'sliderIcon', 'loadingColor', 'feedbackFontSize', 'feedbackColor', 'progressGesture',
  'longPressSpeed', 'doubleTapStep', 'panelStayOnPause',
  'accentColor', 'panelBg', 'chipBg', 'activeBg',
];

export function isUiKey(key: string): boolean {
  return UI_KEYS.indexOf(key) >= 0;
}

/* The default for one UI key (the global defaults table's row for it). */
export function uiDefault(key: string): number | boolean | string {
  switch (key) {
    case 'iconBack': return uiDefaults.iconBack;
    case 'iconPlay': return uiDefaults.iconPlay;
    case 'iconPause': return uiDefaults.iconPause;
    case 'iconReplay': return uiDefaults.iconReplay;
    case 'iconFullscreen': return uiDefaults.iconFullscreen;
    case 'iconLock': return uiDefaults.iconLock;
    case 'iconUnlock': return uiDefaults.iconUnlock;
    case 'iconPreview': return uiDefaults.iconPreview;
    case 'iconMore': return uiDefaults.iconMore;
    case 'iconCast': return uiDefaults.iconCast;
    case 'iconScreenshot': return uiDefaults.iconScreenshot;
    case 'replayText': return uiDefaults.replayText;
    case 'replayFontSize': return uiDefaults.replayFontSize;
    case 'progressTrackColor': return uiDefaults.progressTrackColor;
    case 'progressPlayedColor': return uiDefaults.progressPlayedColor;
    case 'progressBufferedColor': return uiDefaults.progressBufferedColor;
    case 'progressThickness': return uiDefaults.progressThickness;
    case 'sliderIcon': return uiDefaults.sliderIcon;
    case 'loadingColor': return uiDefaults.loadingColor;
    case 'feedbackFontSize': return uiDefaults.feedbackFontSize;
    case 'feedbackColor': return uiDefaults.feedbackColor;
    case 'progressGesture': return uiDefaults.progressGesture;
    case 'longPressSpeed': return uiDefaults.longPressSpeed;
    case 'doubleTapStep': return uiDefaults.doubleTapStep;
    case 'panelStayOnPause': return uiDefaults.panelStayOnPause;
    case 'accentColor': return uiDefaults.accentColor;
    case 'panelBg': return uiDefaults.panelBg;
    case 'chipBg': return uiDefaults.chipBg;
    case 'activeBg': return uiDefaults.activeBg;
    default: return '';
  }
}

/* Move the global default for one UI key (D8's table; returns false for a non-UI key so the
 * caller's switch keeps its own path).  Field-by-field again — the nominal-interface rule. */
export function setUiDefault(key: string, value: number | boolean | string): boolean {
  switch (key) {
    case 'iconBack': uiDefaults.iconBack = value as string; return true;
    case 'iconPlay': uiDefaults.iconPlay = value as string; return true;
    case 'iconPause': uiDefaults.iconPause = value as string; return true;
    case 'iconReplay': uiDefaults.iconReplay = value as string; return true;
    case 'iconFullscreen': uiDefaults.iconFullscreen = value as string; return true;
    case 'iconLock': uiDefaults.iconLock = value as string; return true;
    case 'iconUnlock': uiDefaults.iconUnlock = value as string; return true;
    case 'iconPreview': uiDefaults.iconPreview = value as string; return true;
    case 'iconMore': uiDefaults.iconMore = value as string; return true;
    case 'iconCast': uiDefaults.iconCast = value as string; return true;
    case 'iconScreenshot': uiDefaults.iconScreenshot = value as string; return true;
    case 'replayText': uiDefaults.replayText = value as string; return true;
    case 'replayFontSize': uiDefaults.replayFontSize = value as number; return true;
    case 'progressTrackColor': uiDefaults.progressTrackColor = value as string; return true;
    case 'progressPlayedColor': uiDefaults.progressPlayedColor = value as string; return true;
    case 'progressBufferedColor': uiDefaults.progressBufferedColor = value as string; return true;
    case 'progressThickness': uiDefaults.progressThickness = value as number; return true;
    case 'sliderIcon': uiDefaults.sliderIcon = value as string; return true;
    case 'loadingColor': uiDefaults.loadingColor = value as string; return true;
    case 'feedbackFontSize': uiDefaults.feedbackFontSize = value as number; return true;
    case 'feedbackColor': uiDefaults.feedbackColor = value as string; return true;
    case 'progressGesture': uiDefaults.progressGesture = value as boolean; return true;
    case 'longPressSpeed': uiDefaults.longPressSpeed = value as number; return true;
    case 'doubleTapStep': uiDefaults.doubleTapStep = value as number; return true;
    case 'panelStayOnPause': uiDefaults.panelStayOnPause = value as boolean; return true;
    case 'accentColor': uiDefaults.accentColor = value as string; return true;
    case 'panelBg': uiDefaults.panelBg = value as string; return true;
    case 'chipBg': uiDefaults.chipBg = value as string; return true;
    case 'activeBg': uiDefaults.activeBg = value as string; return true;
    default: return false;
  }
}

/* Resolve the effective style from the instance's effective settings (the caller passes
 * PlayerCore.setting per key — the D8 mechanism already answers override-or-global, so resolve
 * just reads through).  Field-by-field, not a cast: ArkTS treats interfaces nominally. */
export function resolveUi(read: (key: string) => number | boolean | string): UiStyle {
  const s: UiStyle = {
    iconBack: read('iconBack') as string,
    iconPlay: read('iconPlay') as string,
    iconPause: read('iconPause') as string,
    iconReplay: read('iconReplay') as string,
    iconFullscreen: read('iconFullscreen') as string,
    iconLock: read('iconLock') as string,
    iconUnlock: read('iconUnlock') as string,
    iconPreview: read('iconPreview') as string,
    iconMore: read('iconMore') as string,
    iconCast: read('iconCast') as string,
    iconScreenshot: read('iconScreenshot') as string,
    replayText: read('replayText') as string,
    replayFontSize: read('replayFontSize') as number,
    progressTrackColor: read('progressTrackColor') as string,
    progressPlayedColor: read('progressPlayedColor') as string,
    progressBufferedColor: read('progressBufferedColor') as string,
    progressThickness: read('progressThickness') as number,
    sliderIcon: read('sliderIcon') as string,
    loadingColor: read('loadingColor') as string,
    feedbackFontSize: read('feedbackFontSize') as number,
    feedbackColor: read('feedbackColor') as string,
    progressGesture: read('progressGesture') as boolean,
    longPressSpeed: read('longPressSpeed') as number,
    doubleTapStep: read('doubleTapStep') as number,
    panelStayOnPause: read('panelStayOnPause') as boolean,
    accentColor: read('accentColor') as string,
    panelBg: read('panelBg') as string,
    chipBg: read('chipBg') as string,
    activeBg: read('activeBg') as string,
  };
  return s;
}

/* The loading indicator's pure visibility model (the ui-layer 加载与提示 requirement): shown
 * during startup and during buffering, gone when the buffer refills (the spec's scenario:
 * 网络波动导致缓冲 → 显示加载指示，恢复后自动消失).  The edges are edge-triggered on purpose —
 * the native side emits at the ring's empty/refilled edges (audio.c), and the startup case IS
 * that same edge (the ring starts empty).  onVisibleChange lets the component mirror it. */
export class LoadingModel {
  visible: boolean = false;
  private buffering: boolean = false;
  private starting: boolean = false;
  onVisibleChange: ((visible: boolean) => void) | null = null;

  /* The state machine's side: prepare() began, first data has not landed. */
  setStarting(v: boolean): void {
    this.starting = v;
    this.eval();
  }

  /* The native edge: 'buffering' (the ring ran dry) / 'buffered' (it refilled). */
  setBuffering(v: boolean): void {
    this.buffering = v;
    this.eval();
  }

  private eval(): void {
    const v = this.starting || this.buffering;
    if (v === this.visible)
      return;
    this.visible = v;
    if (this.onVisibleChange)
      this.onVisibleChange(v);
  }
}
