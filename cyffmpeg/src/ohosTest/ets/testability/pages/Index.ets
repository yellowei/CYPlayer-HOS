/*
 * The engine test module's stage page (split-cyffmpeg-engine).  TestAbility loads this on
 * window-stage create.  The surface-driven suites (Screenshot, HwPlayback's render cases)
 * need live glasses: the tiny offscreen a/b/rebind surfaces and the frame-native-size shot
 * glass (320x240 PHYSICAL px so the GL readback answers 1:1).  The page only provides the
 * surfaces and reports them through the shared recorder — each test binds its own kernel.
 * This mirrors the cyplayer stage's surface contract so the ported Screenshot suite runs.
 */
import { recorder, SurfaceRef } from '../../shared/InjectionRecorder';
import { setRenderFlip } from '../../../../../Index';

@Entry
@Component
struct TestStage {
  private ctrlA: XComponentController = new XComponentController();
  private ctrlB: XComponentController = new XComponentController();
  private ctrlR: XComponentController = new XComponentController();
  private shotCtrl: XComponentController = new XComponentController();

  aboutToAppear() {
    /* The authored quad comes out V-mirrored on the device screen (the cyplayer stage's
     * 2026-12-05 measurement); ask for the flip process-globally before any surface's onLoad
     * creates a renderer, exactly as the demo and the cyplayer stage do. */
    setRenderFlip(0, true);
  }

  private report(which: string, ctrl: XComponentController): void {
    const rect = ctrl.getXComponentSurfaceRect();
    const ref: SurfaceRef = {
      id: ctrl.getXComponentSurfaceId(),
      w: rect.surfaceWidth,
      h: rect.surfaceHeight,
    };
    if (which === 'a') {
      recorder.testSurfaces.a = ref;
    } else if (which === 'b') {
      recorder.testSurfaces.b = ref;
    } else if (which === 'shot') {
      recorder.testSurfaces.shot = ref;
    } else {
      recorder.testSurfaces.rebind = ref;
    }
  }

  build() {
    Stack() {
      Column() {
        Text('cyffmpeg test stage')
          .fontSize(16)
          .textAlign(TextAlign.Center)
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)

      /* Tiny offscreen live surfaces for the fallback / rebind tests. */
      XComponent({ id: 'test_a', type: XComponentType.SURFACE, controller: this.ctrlA })
        .width(2).height(2).position({ x: -10, y: -20 })
        .onLoad(() => { this.report('a', this.ctrlA); })
      XComponent({ id: 'test_b', type: XComponentType.SURFACE, controller: this.ctrlB })
        .width(2).height(2).position({ x: -10, y: -30 })
        .onLoad(() => { this.report('b', this.ctrlB); })
      XComponent({ id: 'test_rebind', type: XComponentType.SURFACE, controller: this.ctrlR })
        .width(2).height(2).position({ x: -10, y: -40 })
        .onLoad(() => { this.report('rebind', this.ctrlR); })

      /* The screenshot glass — PHYSICAL px (px2vp) so the readback is 1:1; on-screen top-left,
       * hitTestBehavior None so it never eats an injected click. */
      XComponent({ id: 'test_shot', type: XComponentType.SURFACE, controller: this.shotCtrl })
        .width(px2vp(320)).height(px2vp(240))
        .position({ x: 0, y: 0 })
        .hitTestBehavior(HitTestMode.None)
        .onLoad(() => { this.report('shot', this.shotCtrl); })
    }
    .width('100%')
    .height('100%')
  }
}