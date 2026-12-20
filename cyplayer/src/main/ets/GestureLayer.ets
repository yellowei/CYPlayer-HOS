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
  private speedBoosted: boolean = false;  /* did a long press actually enter the boost?  the
                                          * restore fires only when we did — a stray release
                                          * cannot trample a speed the host set elsewhere */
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
  }

  tap(): void {
    if (this.locked) {
      this.feedback = 'locked';
      return;
    }
    if (!this.gate('tap'))
      return;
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
        return;
      }
      if (x > w * 2 / 3) {
        let t: number = this.positionUs + stepUs;
        if (this.durationUs > 0 && t > this.durationUs)
          t = this.durationUs;          /* clamp <= duration */
        this.verbs.seekTo(t);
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
  private midline: number = 0;
  private containerHeight: number = 0;      /* the ACTUAL container height — 3.3 (D-ux8): the vertical
                                    * drag's denominator, so one full-height drag = the full
                                    * volume range on every device (the old midline denominator
                                    * coupled the feel to the width).  Named containerHeight, NOT height: an @Component struct
                                    * inherits CustomComponent's own 'height' property, and the
                                    * first landing hit exactly that ('not assignable to the same
                                    * property in base type CustomComponent') */

  aboutToAppear(): void {
    this.model.progressGesture = this.style.progressGesture;
    this.model.longPressSpeed = this.style.longPressSpeed;   /* 3.2: the 长按倍速值 key —
                                                             * same mirror pattern as below */
    this.model.doubleTapStep = this.style.doubleTapStep;   /* 3.1: the step reads from
                                                             * 双击快进步长 — the per-instance
                                                             * override or the global default,
                                                             * resolved by the style above */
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
              this.feedback = this.model.swipeHorizontal(e.offsetX, this.midline * 2);
            })
            .onActionEnd((e: GestureEvent) => {
              this.feedback = this.model.swipeHorizontal(e.offsetX, this.midline * 2);
              this.model.release();   /* 松手即生效 — the ONE seekTo fires here */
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
              this.feedback = this.model.dragVertical(e.offsetY, this.containerHeight, side);
              this.model.release();   /* one-shot drags: the release IS the end */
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
              if (w > 0 && fx >= 0 && (fx < w / 3 || fx > w * 2 / 3)) {
                this.model.activity();
              } else {
                this.model.tap();
              }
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
              this.feedback = this.model.feedback;
            })
            .onActionEnd(() => { this.model.longPressEnd(); })
            .onActionCancel(() => { this.model.longPressEnd(); })
        )
        .priorityGesture(
          TapGesture({ count: 2 })
            /* D-ux5's zones need the finger's x; the Stack is full-bleed, so globalX is the
             * component's x — the same coordinate space the vertical drag's side detection
             * already reads.  No finger info = -1 = the center zone (play/pause). */
            .onAction((e: GestureEvent) => {
              const fx: number = e.fingerList.length > 0 ? e.fingerList[0].globalX : -1;
              this.model.doubleTap(fx, this.midline * 2);
              this.feedback = this.model.feedback;
            })
        )

      if (this.feedback !== '') {
        Text(this.feedback)
          .fontSize(this.style.feedbackFontSize).fontColor(this.style.feedbackColor)
          .padding(6).backgroundColor('#66000000').borderRadius(4)
          /* The label must never eat input — the spec wants feedback shown DURING gestures,
           * and a label that swallows the next touch breaks exactly that.  The injection
           * test found this: a click at screen center lands on the centered label. */
          .hitTestBehavior(HitTestMode.None)
      }
    }
    .width('100%').height('100%')
    .onAreaChange((_o: Area, n: Area) => {
      const s = n.width as number;
      this.midline = s / 2;   /* the spec's 左/右 halves are screen halves */
      this.containerHeight = n.height as number;   /* 3.3 (D-ux8): the sensitivity denominator */
    })
  }
}
