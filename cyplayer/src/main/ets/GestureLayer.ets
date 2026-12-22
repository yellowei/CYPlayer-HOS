/*
 * Task 3.2's gesture layer — the ui-layer spec's 手势控制 requirement (D1: the UI layer lives
 * in the HAR).  The same split as ControlPanel.ets: GestureModel is the pure logic — the
 * spec's scenarios run against it in ohosTest — and the @Component below is thin ArkUI
 * gesture wiring over it.
 *
 * THE SPEC'S LIST, and where each verb lands:
 *   左右滑动 seek      -> the bridge's seekTo (playback.h: the playback thread performs it);
 *                        proportional to the swipe (按滑动量), full width = full duration.
 *   右侧上下滑动 音量   -> the bridge's setVolume; 松手即生效 — the drag PREVIEWs, the release
 *                        COMMITS (the spec's words, made literal in the model).
 *   左侧上下滑动 亮度   -> window brightness via the window API (no system permission needed
 *                        for the app's own window — the spec's parenthetical, so this is the
 *                        path; the host wires setBrightness, the demo calls window).
 *   单击显隐            -> 3.1's PanelModel.tap (the panel's scenario already owns it);
 *                        3.4 (D-ux5) routes a zone single-tap to model.activity() — re-arm
 *                        without toggle, so a double-tap seek can't flash the panel.
 *   双击                -> the host's control delegate (the source project wired this on BOTH
 *                        kernels — it is the one verb that is the host's, not the library's).
 *   触发条件门          -> setGate: the host answers per gesture BEFORE recognition; a veto
 *                        must not touch the others (the scenario says exactly that).
 *   长按倍速 (D-ux6)    -> verbs.setSpeed: the hold enters the 长按倍速值 setting's rate, the
 *                        lift restores 1x (refine-player-ux 3.2).
 *   锁定后输入失效      -> the 锁屏 requirement's edge, owned here: locked = every gesture and
 *                        panel input dead, only unlock works (the scenario: 锁定状态下左右
 *                        滑动 → 进度不变).
 *
 * Feedback strings: the spec wants 进度反馈/音量反馈 during the gestures; the model PRODUCES
 * the text (the test asserts it), the component shows it, and 3.5's 操作提示 component is
 * where the styling lands.
 */

import { UiStyle, resolveUi, uiDefault } from './UiSettings';
import { StyleIcon } from './StyleIcon';   /* player-ui-polish 4.1 (D5): the feedback graphics —
                                           * built-in vectors instead of platform emoji */
/* D-ux9 (5.3): the seek pill's human time — the same formatter the panel's time ends use. */
import { formatTimeUs } from './TimeFormat';
import { hilog } from '@kit.PerformanceAnalysisKit';   /* TEMP UX53 probe — remove after 5.3 */

/* The verbs — the host wires them (the demo wires to the bridge; brightness is the window
 * API, which the host performs — D11's in-library management). */
export interface GestureVerbs {
  seekTo: (targetUs: number) => void;
  setVolume: (vol: number) => void;
  setBrightness: (level: number) => void;
  panelTap: () => void;
  doubleTap: () => void;
  setSpeed: (rate: number) => void;   /* refine-player-ux 3.2 (D-ux6): the long-press boost */
  panelActivity?: () => void;         /* refine-player-ux 3.4 (D-ux5): re-arm the panel WITHOUT
                                       * toggling.  A zone single-tap routes here instead of
                                       * panelTap, so a double-tap seek can't flash the panel.
                                       * OPTIONAL: an unwired host gets suppression-without-
                                       * re-arm — the suppression IS the routing's point. */
}

/* The trigger-condition gate: gesture names are 'seek' | 'volume' | 'brightness' | 'tap' |
 * 'doubleTap' | 'longPress'.  Return false to veto that gesture's entry into recognition. */
export type GestureGate = (gesture: string) => boolean;

export class GestureModel {
  volume: number = 1.0;          /* the renderer's full volume until a swipe says otherwise */
  brightness: number = 1.0;      /* the window's own brightness, [0,1] */
  locked: boolean = false;       /* the 锁屏 requirement's flag — see the header */
  progressGesture: boolean = true;  /* the settings-api 进度手势开关 — the component mirrors it
                                     * from the resolved style; off vetoes the seek gesture alone
                                     * (the gate stays the host's own knob, separate mechanism) */
  doubleTapStep: number = 10;    /* 双击快进步长（秒）— refine-player-ux 3.1 (D-ux5): the
                                   component mirrors the resolved style into this, so the zone
                                   double-tap's step reads from the settings key; 10 is the
                                   shipped default (UiSettings' uiDefaults.doubleTapStep) */
  longPressSpeed: number = 2;    /* 长按倍速值 — refine-player-ux 3.2 (D-ux6): the component
                                   mirrors the resolved style into this (same pattern as
                                   doubleTapStep); 2 is the shipped default */
  feedback: string = '';         /* the spec's 反馈 text; 3.5 styles the component that shows it */
  private verbs: GestureVerbs;
  private gate: GestureGate = () => true;
  private positionUs: number = 0;
  private durationUs: number = 0;
  private previewVolume: number = -1;   /* the drag's running value; release commits it */
  private previewSeekUs: number = -1;   /* the swipe's preview position; release commits it */
  lastSeekDeltaUs: number = -1;         /* D-ux9 (5.3): the live swipe delta in µs — the seek
                                         * pill shows "+12s → 01:35:45": the delta half is the
                                         * model's, the human-time half the component's */
  speedBoosted: boolean = false;  /* did a long press actually enter the boost?  the restore fires
                                   * only when we did — a stray release cannot trample a speed the
                                   * host set elsewhere.  PUBLIC for player-ui-design 4.2
                                   * (D-design7): the component renders the 快进中 flag from it. */
  private seekBaseUs: number = -1;      /* the drag-start position anchor — a mid-drag status
                                         * poll must not shift the preview's base (D-ux3) */

  /* verbs is optional so the @Component below can give `model` a default (ArkTS wants the
   * initializer); the no-op fallback is what a host that wires nothing gets. */
  constructor(verbs?: GestureVerbs) {
    this.verbs = verbs ?? ({ seekTo: () => {}, setVolume: () => {}, setBrightness: () => {},
                              panelTap: () => {}, doubleTap: () => {},
                              setSpeed: () => {} } as GestureVerbs);
  }

  setGate(fn: GestureGate): void { this.gate = fn; }

  /* The model needs the current position/duration to answer a swipe — the component feeds
   * them from playbackStatus (the bridge's numbers; no invented smoothing). */
  setStatus(positionUs: number, durationUs: number): void {
    this.positionUs = positionUs;
    this.durationUs = durationUs;
  }

  /* 左右滑动 seek — dx in px, widthPx the surface width; full width = full duration.
   * Right swipe forward.  The gate answers BEFORE recognition (the spec's wording). */
  swipeHorizontal(dxPx: number, widthPx: number): string {
    if (this.locked) {
      this.feedback = 'locked';
      return this.feedback;
    }
    if (!this.gate('seek'))
      return '';
    if (!this.progressGesture)          /* the settings switch — the seek gesture alone */
      return '';
    if (this.durationUs <= 0 || widthPx <= 0)
      return '';
    const deltaUs = Math.round(dxPx / widthPx * this.durationUs);
    if (this.seekBaseUs < 0)
      this.seekBaseUs = this.positionUs;   /* anchor at drag start — a poll cannot shift it */
    let target = this.seekBaseUs + deltaUs;
    if (target < 0) target = 0;
    if (target > this.durationUs) target = this.durationUs;
    this.previewSeekUs = target;           /* the swipe PREVIEWs; release() fires the ONE seek
                                            * (D-ux3: a 1 s drag at 60 fps would otherwise be
                                            * ~60 flush+reseeks — a seek storm) */
    this.lastSeekDeltaUs = deltaUs;        /* D-ux9 (5.3): the pill's "+12s" half */
    this.feedback = 'seek ' + Math.round(deltaUs / 1000) + ' ms';
    return this.feedback;
  }

  /* Entry point 2 (D-ux3, one shape two entry points): ControlPanel's progress drag feeds the
   * SAME preview — the panel gates with its own touch handling, so this is ungated. */
  previewSeek(targetUs: number): void {
    let t = targetUs;
    if (t < 0) t = 0;
    if (this.durationUs > 0 && t > this.durationUs) t = this.durationUs;
    this.previewSeekUs = t;
  }

  /* The render read: while dragging, the knob and the played bar show the PREVIEW position,
   * not the 500 ms-polled one (task 2.3's component consumes this). */
  previewPositionUs(): number {
    return this.previewSeekUs >= 0 ? this.previewSeekUs : this.positionUs;
  }

  seeking(): boolean { return this.previewSeekUs >= 0; }

  /* D-ux9 (5.3): the live volume level for the right-side bar: the drag's preview while one
   * runs, the committed value otherwise. */
  volumeLevel(): number { return this.previewVolume >= 0 ? this.previewVolume : this.volume; }

  /* 上下滑动 — right side volume, left side brightness (the spec's split).  dy positive =
   * finger moved DOWN = value down.  The drag previews; release() commits (松手即生效). */
  dragVertical(dyPx: number, heightPx: number, side: string): string {
    if (this.locked) {
      this.feedback = 'locked';
      return this.feedback;
    }
    if (side === 'right') {
      if (!this.gate('volume'))
        return '';
      const delta = heightPx > 0 ? dyPx / heightPx : 0;
      let v = this.volume - delta;          /* up = louder */
      if (v < 0) v = 0;
      if (v > 1) v = 1;
      this.previewVolume = v;
      this.feedback = 'volume ' + Math.round(v * 100) + '%';
    } else {
      if (!this.gate('brightness'))
        return '';
      const delta = heightPx > 0 ? dyPx / heightPx : 0;
      let b = this.brightness - delta;      /* up = brighter */
      if (b < 0) b = 0;
      if (b > 1) b = 1;
      this.brightness = b;
      this.verbs.setBrightness(b);          /* brightness commits live — it is the window's
                                             * own knob; volume is the one the spec says
                                             * takes effect on release */
      this.feedback = 'brightness ' + Math.round(b * 100) + '%';
    }
    return this.feedback;
  }

  release(): void {
    if (this.previewVolume >= 0) {
      this.volume = this.previewVolume;
      this.verbs.setVolume(this.volume);    /* 松手即生效 — the commit lives here */
      this.previewVolume = -1;
    }
    if (this.previewSeekUs >= 0) {
      let target = this.previewSeekUs;      /* D-ux3: release fires exactly ONE seekTo, at the
                                             * previewed target, clamped to [0, duration] */
      this.previewSeekUs = -1;
      this.seekBaseUs = -1;
      if (target < 0) target = 0;
      if (this.durationUs > 0 && target > this.durationUs) target = this.durationUs;
      this.verbs.seekTo(target);
    }
  }

  /* A canceled pan commits nothing but must not leave a STALE anchor either — otherwise the
   * NEXT drag would anchor to the canceled one's base. */
  cancel(): void {
    this.previewSeekUs = -1;
    this.seekBaseUs = -1;
    this.previewVolume = -1;
    this.lastSeekDeltaUs = -1;   /* D-ux9 (5.3): a canceled drag leaves no stale pill text */
  }

  tap(): void {
    if (this.locked) {
      this.feedback = 'locked';
      return;
    }
    if (!this.gate('tap'))
      return;
    hilog.info(0x0000, 'UX53', 'model tap verb');   /* TEMP */
    this.verbs.panelTap();
  }

  /* refine-player-ux 3.4 — D-ux5's double-fire mitigation.  The component routes a single-tap
   * that falls in a seek zone here instead of tap(): re-arm the panel, do NOT toggle it, so a
   * double-tap seek cannot flash the panel even if ArkUI delivers the single-tap path while
   * the double is pending.  Lock and gate answer first, same as tap() — 'tap' stays the gate
   * name for the whole single-tap vocabulary, one gesture.  A host that never wires
   * panelActivity gets suppression without re-arm: harmless — the routing's whole job is the
   * suppression, the re-arm is a bonus for wired hosts. */
  activity(): void {
    if (this.locked) {
      this.feedback = 'locked';
      return;
    }
    if (!this.gate('tap'))
      return;
    hilog.info(0x0000, 'UX53', 'model activity verb');   /* TEMP */
    if (this.verbs.panelActivity)
      this.verbs.panelActivity();
  }

  /* refine-player-ux 3.1 — D-ux5's zone double-tap: left 1/3 seeks back one step, right 1/3
   * seeks forward one step, the center keeps the existing play/pause.  Position is OPTIONAL:
   * a caller without coordinates is the center zone, so the pre-3.1 call shape (and the host
   * delegate test) stands untouched.  The gate answers FIRST — 'doubleTap' covers all three
   * zones as ONE gesture name: a host vetoing it vetoes the whole zone vocabulary, which is
   * the honest reading of one gesture.  The step reads from 双击快进步长 (doubleTapStep). */
  doubleTap(xPx?: number, widthPx?: number): void {
    if (this.locked) {
      this.feedback = 'locked';
      return;
    }
    if (!this.gate('doubleTap'))
      return;
    const w: number = widthPx ?? 0;
    const x: number = xPx ?? w / 2;      /* no position info = the center */
    if (w > 0 && x >= 0) {
      const stepUs: number = this.doubleTapStep * 1000000;   /* the key is in seconds */
      if (x < w / 3) {
        let t: number = this.positionUs - stepUs;
        if (t < 0)
          t = 0;                        /* clamp >= 0 */
        this.verbs.seekTo(t);
        this.feedback = '⏪ ' + this.doubleTapStep + ' 秒';   /* 4.1 (D-design7): the zone flash's
          * text — today the zone seek fired seekTo and set NO feedback, so the double-tap was
          * silent; the flash now names the step on the side it happened. */
        return;
      }
      if (x > w * 2 / 3) {
        let t: number = this.positionUs + stepUs;
        if (this.durationUs > 0 && t > this.durationUs)
          t = this.durationUs;          /* clamp <= duration */
        this.verbs.seekTo(t);
        this.feedback = '⏩ ' + this.doubleTapStep + ' 秒';   /* 4.1: forward side's flash text */
        return;
      }
    }
    this.verbs.doubleTap();             /* the center: today's play/pause delegate */
  }

  /* The 锁屏 requirement: locked = gestures and panel input dead, only unlock works. */
  /* refine-player-ux 3.2 — D-ux6's long-press speed: the hold enters the 长按倍速值 setting's
   * rate (the per-instance override or the global default), the lift restores 1x.  The boost
   * is TRACKED — the restore fires only if this press actually entered a speed, so a stray
   * release cannot trample a speed the host set elsewhere.  Lock and gate answer first, like
   * every other gesture here. */
  longPress(): void {
    if (this.locked) {
      this.feedback = 'locked';
      return;
    }
    if (!this.gate('longPress'))
      return;
    this.speedBoosted = true;
    this.verbs.setSpeed(this.longPressSpeed);
    this.feedback = 'speed ' + this.longPressSpeed + 'x';
  }

  /* The lift — onActionEnd AND onActionCancel both land here (a hold that turns into a
   * movement still restores; cancel means recognition stopped, and the boost already fired). */
  longPressEnd(): void {
    if (this.speedBoosted) {
      this.speedBoosted = false;
      this.verbs.setSpeed(1.0);   /* 松手恢复常速 */
    }
  }

  lock(): void { this.locked = true; }

  unlock(): void { this.locked = false; }

  /* player-ui-design 4.3 (D-design7): the confirmation toast.  A transient confirmation
   * (锁定/倍速切换/清晰度切换) renders as an auto-fading toast INSTEAD of the sticky centered
   * label — gesture feedback (volume/brightness) still tracks the finger.  The toast auto-fades
   * after ~1 s with no following gesture; onToast mirrors every change for the component's
   * reactivity (a plain field would not re-render it). */
  toastText: string = '';
  onToast: ((text: string) => void) | null = null;
  private toastTimer: number = -1;

  confirm(text: string): void {
    this.toastText = text;
    if (this.onToast)
      this.onToast(text);
    if (this.toastTimer >= 0)
      clearTimeout(this.toastTimer);
    this.toastTimer = setTimeout(() => {
      this.toastText = '';
      this.toastTimer = -1;
      if (this.onToast)
        this.onToast('');
    }, 1000);
  }
}

/* The wiring.  ArkUI resolves taps vs pans on its own (a pan needs movement, a tap is a clean
 * click); the two TapGesture counts need priorityGesture so the double wins over the single.
 * The side of a vertical drag is the touch's globalX vs the container's midline — the spec's
 * 左/右 halves, measured on the screen, not on the component. */
@Component
export struct GestureLayer {
  model: GestureModel = new GestureModel();
  style: UiStyle = resolveUi(uiDefault);   /* the feedback label's look (3.5: the ui-layer's
                                            * "样式可经设置 API 定制" lands through UiSettings) */
  @State feedback: string = '';
  /* D-ux9 (5.3): which SHAPE the feedback renders as — 'seek' (center pill with human time),
   * 'volume' (right bar + 🔊), 'brightness' (left bar + ☀), 'text' (the plain centered label
   * the tap/long-press/double-tap paths produce).  The model keeps producing its strings;
   * the shapes are rendering, not new spec text. */
  @State feedbackKind: string = '';
  @State midline: number = 0;
  @State compWidth: number = 0;            /* D-ux9 (5.3): the COMPONENT's width — .position() is
                                            * component-relative, but the right bar wants a margin
                                            * from the right EDGE, so the screen-width midline
                                            * arithmetic would put it off-screen (measured: the bar
                                            * clipped to a sliver at x=1066 on a 1080 screen). */
  @State containerHeight: number = 0;      /* the ACTUAL container height — 3.3 (D-ux8): the vertical
                                    * drag's denominator, so one full-height drag = the full
                                    * volume range on every device (the old midline denominator
                                    * coupled the feel to the width).  Named containerHeight, NOT height: an @Component struct
                                    * inherits CustomComponent's own 'height' property, and the
                                    * first landing hit exactly that ('not assignable to the same
                                    * property in base type CustomComponent') */

  @State flashSide: string = '';           /* player-ui-design 4.1 (D-design7): which side the zone
                                            * double-tap's flash renders on ('left'/'right') */
  @State boosting: boolean = false;        /* 4.2: the 快进中 flag shows while the boost is held */
  @State toastText: string = '';           /* 4.3: the confirmation toast — mirrors model.toastText
                                            * via onToast (a plain field would not re-render) */

  aboutToAppear(): void {
    this.model.progressGesture = this.style.progressGesture;
    this.model.onToast = (t: string) => { this.toastText = t; };   /* 4.3: the toast mirrors */
    this.model.longPressSpeed = this.style.longPressSpeed;   /* 3.2: the 长按倍速值 key —
                                                             * same mirror pattern as below */
    this.model.doubleTapStep = this.style.doubleTapStep;   /* 3.1: the step reads from
                                                             * 双击快进步长 — the per-instance
                                                             * override or the global default,
                                                             * resolved by the style above */
  }

  /* D-ux9 (5.3): the bar's fill level and the pill's text — the model holds the numbers,
   * the component holds the shape.  The text look stays governed by feedbackFontSize/
   * feedbackColor (the spec's style keys) in every shape. */
  private barLevel(): number {
    return this.feedbackKind === 'volume' ? this.model.volumeLevel() : this.model.brightness;
  }

  private seekPillText(): string {
    const d = this.model.lastSeekDeltaUs;
    if (d < 0)
      return this.feedback;      /* locked, or nothing to show: the raw string */
    const sign = d >= 0 ? '+' : '-';
    return sign + Math.round(Math.abs(d) / 1000) + 's → ' +
      formatTimeUs(this.model.previewPositionUs());
  }

  build() {
    Stack() {
      /* The gesture surface is the whole area; children (the player, the panel) ride above it
       * and consume their own taps — the panel's buttons must not also fire the layer's tap. */
      Column()
        .width('100%').height('100%')
        .gesture(
          PanGesture({ direction: PanDirection.Horizontal })
            .onActionUpdate((e: GestureEvent) => {
              /* D-ux3: every move updates the PREVIEW, no kernel seek — release commits once */
              this.feedbackKind = 'seek';
              this.feedback = this.model.swipeHorizontal(e.offsetX, this.midline * 2);
            })
            .onActionEnd((e: GestureEvent) => {
              this.feedbackKind = 'seek';
              this.feedback = this.model.swipeHorizontal(e.offsetX, this.midline * 2);
              this.model.release();   /* 松手即生效 — the ONE seekTo fires here */
              hilog.info(0x0000, 'UX53', 'hpan end fb=%{public}s', this.feedback);   /* TEMP */
            })
            .onActionCancel(() => { this.model.cancel(); })
        )
        .gesture(
          PanGesture({ direction: PanDirection.Vertical })
            .onActionEnd((e: GestureEvent) => {
              if (e.fingerList.length === 0)
                return;
              const side = e.fingerList[0].globalX > this.midline ? 'right' : 'left';
              /* D-ux8: the denominator is the container's HEIGHT, not the width/2 midline —
               * the side detection above still reads the midline; only the sensitivity
               * denominator changed (full-height drag = full range, device-independent). */
              /* D-ux9 (5.3): the side decides the shape — right bar 🔊, left bar ☀ */
              this.feedbackKind = side === 'right' ? 'volume' : 'brightness';
              this.feedback = this.model.dragVertical(e.offsetY, this.containerHeight, side);
              this.model.release();   /* one-shot drags: the release IS the end */
              hilog.info(0x0000, 'UX53', 'vpan end side=%{public}s fb=%{public}s',
                side, this.feedback);   /* TEMP */
            })
            .onActionCancel(() => { this.model.cancel(); })
        )
        .gesture(
          TapGesture({ count: 1 })
            /* refine-player-ux 3.4 (D-ux5's double-fire mitigation): a single-tap in a seek
             * zone routes to activity() — re-arm, no toggle — so a double-tap seek can't flash
             * the panel even if ArkUI delivers the single-tap path while the double is
             * pending.  Center taps keep today's behavior (tap() = toggle).  The zone decision
             * is the component's, same as the vertical drag's side detection (3.3); the
             * thresholds mirror doubleTap()'s, so the two recognizers agree on the zones. */
            .onAction((e: GestureEvent) => {
              const fx: number = e.fingerList.length > 0 ? e.fingerList[0].globalX : -1;
              const w: number = this.midline * 2;
              hilog.info(0x0000, 'UX53', 'tap recognizer fx=%{public}f', fx);   /* TEMP */
              if (w > 0 && fx >= 0 && (fx < w / 3 || fx > w * 2 / 3)) {
                this.model.activity();
              } else {
                this.model.tap();
              }
              this.feedbackKind = 'text';
              this.feedback = this.model.feedback;
            })
        )
        .priorityGesture(
          LongPressGesture()
            /* D-ux6: the hold enters the boost, the lift restores 1x.  PRIORITY, because the
             * single tap waits for the finger-lift — without priority every boost would end
             * in a panel toggle.  onActionCancel restores too: a hold that turns into a
             * movement still ends the boost.  Quick taps still reach Tap 1 (it recognizes at
             * the lift, before the 500 ms hold timer fires). */
            .onAction(() => {
              this.model.longPress();
              this.boosting = this.model.speedBoosted;   /* 4.2: the flag shows while held */
              this.feedbackKind = 'text';
              this.feedback = this.model.feedback;
            })
            .onActionEnd(() => {
              this.model.longPressEnd();
              this.boosting = this.model.speedBoosted;   /* 4.2: gone on the lift */
            })
            .onActionCancel(() => {
              this.model.longPressEnd();
              this.boosting = this.model.speedBoosted;
            })
        )
        .priorityGesture(
          TapGesture({ count: 2 })
            /* D-ux5's zones need the finger's x; the Stack is full-bleed, so globalX is the
             * component's x — the same coordinate space the vertical drag's side detection
             * already reads.  No finger info = -1 = the center zone (play/pause). */
            .onAction((e: GestureEvent) => {
              const fx: number = e.fingerList.length > 0 ? e.fingerList[0].globalX : -1;
              const w: number = this.midline * 2;
              this.model.doubleTap(fx, w);
              this.feedback = this.model.feedback;
              /* 4.1 (D-design7): a zone double-tap flashes on that side; the center keeps the
               * plain label.  The component mirrors the model's zone split (x < w/3 / x > 2w/3). */
              if (w > 0 && fx >= 0 && fx < w / 3) {
                this.feedbackKind = 'zone';
                this.flashSide = 'left';
              } else if (w > 0 && fx >= 0 && fx > w * 2 / 3) {
                this.feedbackKind = 'zone';
                this.flashSide = 'right';
              } else {
                this.feedbackKind = 'text';
              }
            })
        )

      if (this.feedback !== '') {
        if (this.feedbackKind === 'volume' || this.feedbackKind === 'brightness') {
          /* D-ux9 (5.3): the side bars — volume right with 🔊, brightness left with ☀.  Every
           * shape carries HitTestMode.None (the standing overlay lesson): an overlay that eats
           * the click breaks the next gesture, and these sit exactly where the next gesture
           * lands (the injection test found this with the centered label). */
          Column({ space: 8 }) {
            /* player-ui-polish 4.1 (D5): the side bars' graphics are the built-in vectors
             * (volume-2 / sun), tinted by feedbackColor — the spec's 提示图形矢量化. */
            StyleIcon({ iconKey: this.feedbackKind === 'volume' ? 'volume' : 'sun',
              iconSize: this.style.feedbackFontSize + 6, iconColor: this.style.feedbackColor })
            Stack({ alignContent: Alignment.Bottom }) {
              Column()
                .width(6)
                .height(Math.round(this.barLevel() * 160))
                .backgroundColor(this.style.feedbackColor)
                .borderRadius(3)
            }
            .width(6)
            .height(160)
            .backgroundColor('#66000000')
            .borderRadius(3)
          }
          .position({
            x: this.feedbackKind === 'volume' ? this.compWidth - 76 : 24,
            y: (this.containerHeight - 220) / 2
          })
          .hitTestBehavior(HitTestMode.None)
        } else if (this.feedbackKind === 'seek') {
          /* D-ux9 (5.3): the center pill with human time during the horizontal swipe
           * ("+12s → 01:35:45" shape); a locked swipe or a missing delta falls back to the
           * raw string. */
          Text(this.seekPillText())
            .fontSize(this.style.feedbackFontSize).fontColor(this.style.feedbackColor)
            .padding({ left: 12, right: 12, top: 6, bottom: 6 })
            .backgroundColor('#66000000').borderRadius(18)
            .hitTestBehavior(HitTestMode.None)
        } else if (this.feedbackKind === 'zone') {
          /* 4.1 (D-design7): the zone double-tap's radial hint, on the side it happened.
           * player-ui-polish 4.1 (D5): the direction graphic is the built-in rewind /
           * fast-forward vector + the step text (the model's '⏪ N 秒' string stays for the
           * tests; the pixels split it into icon + text).  A locked tap keeps the raw label. */
          if (this.feedback === 'locked') {
            Text(this.feedback)
              .fontSize(this.style.feedbackFontSize).fontColor(this.style.feedbackColor)
              .padding(6).backgroundColor('#66000000').borderRadius(4)
              .hitTestBehavior(HitTestMode.None)
          } else {
            Row({ space: 6 }) {
              StyleIcon({ iconKey: this.flashSide === 'left' ? 'zoneBack' : 'zoneForward',
                iconSize: 18, iconColor: this.style.feedbackColor })
              Text((this.flashSide === 'left' ? '快退 ' : '快进 ') + this.model.doubleTapStep + ' 秒')
                .fontSize(this.style.feedbackFontSize + 2).fontColor(this.style.feedbackColor)
            }
            .padding({ left: 16, right: 16, top: 10, bottom: 10 })
            .backgroundColor('#66000000').borderRadius(24)
            .position({ x: this.flashSide === 'left' ? 24 : this.compWidth - 160,
              y: this.containerHeight / 2 - 30 })
            .hitTestBehavior(HitTestMode.None)
          }
        } else {
          /* The plain centered label — the tap/long-press/double-tap paths' strings. */
          Text(this.feedback)
            .fontSize(this.style.feedbackFontSize).fontColor(this.style.feedbackColor)
            .padding(6).backgroundColor('#66000000').borderRadius(4)
            .hitTestBehavior(HitTestMode.None)
        }
      }

      /* 4.2 (D-design7): the 快进中 flag — a top pill while the long-press boost is held, gone
       * on release (the model's speedBoosted drives boosting). */
      if (this.boosting) {
        Text(this.model.longPressSpeed.toFixed(1) + 'x 快进中')
          .fontSize(14).fontColor('#FFFFFF')
          .padding({ left: 14, right: 14, top: 6, bottom: 6 })
          .backgroundColor('#66000000').borderRadius(16)
          .position({ x: this.compWidth / 2 - 60, y: 40 })
          .hitTestBehavior(HitTestMode.None)
      }

      /* 4.3 (D-design7): the confirmation toast — auto-fading (~1 s, the model's timer); it
       * replaces the sticky centered label FOR confirmations. */
      if (this.toastText !== '') {
        Text(this.toastText)
          .fontSize(this.style.feedbackFontSize).fontColor(this.style.feedbackColor)
          .padding({ left: 16, right: 16, top: 8, bottom: 8 })
          .backgroundColor('#66000000').borderRadius(8)
          .position({ x: this.compWidth / 2 - 70, y: this.containerHeight / 2 - 20 })
          .hitTestBehavior(HitTestMode.None)
      }
    }
    .width('100%').height('100%')
    .onAreaChange((_o: Area, n: Area) => {
      const s = n.width as number;
      this.midline = s / 2;   /* the spec's 左/右 halves are screen halves */
      this.compWidth = s;     /* D-ux9 (5.3): .position() is component-relative */
      this.containerHeight = n.height as number;   /* 3.3 (D-ux8): the sensitivity denominator */
    })
  }
}
