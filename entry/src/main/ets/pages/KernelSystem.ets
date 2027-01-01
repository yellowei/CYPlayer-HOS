/*
 * Task 5.4 (split-cyffmpeg-engine, D4) — the system-kernel demo page.
 *
 * THE CONTRAST TO KernelFFmpeg.ets: this page pins the kernel with `kernel: 'system'`, so
 * resolveKernel hands back kernel A (AVPlayerCore) no matter whether the engine is registered.
 * That is the explicit-ask half of the optionality contract — a host that wants the lightweight
 * system player (smaller footprint, no native .so) asks for it by name and gets exactly it, even
 * on a device where the engine is also installed.  Kernel A is a capability subset (local /
 * HTTP(S) / HLS); the panel gate hides the engine-only protocols accordingly.
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { PlayerView, PlayerViewController } from '@cy/harmonyos-player';
import { D_ACCENT, D_TXT, D_MUTED, D_PANEL_HI, D_LINE, D_BG } from '../common/DemoTheme';
import { setFullscreenOrientation } from '../common/Fullscreen';

const DOMAIN = 0xC123;
const TAG = 'cyplayer-demo';

@Entry
@Component
struct KernelSystem {
  @State status: string = '(kernel A — AVPlayer, pinned via kernel:"system")';
  /* Immersive window (EntryAbility): the system-bar avoid heights in px, published to AppStorage. */
  @StorageProp('demoSafeTopPx') safeTopPx: number = 0;
  @StorageProp('demoSafeBottomPx') safeBottomPx: number = 0;
  /* Fullscreen (2026-12-22): the host owns the transition — the page chrome hides, the player
   * card takes the whole window, landscape is requested (D11: landscape IS fullscreen). */
  @State isFs: boolean = false;
  private fixture: string = '';
  private viewCtrl: PlayerViewController = new PlayerViewController();

  private toggleFullscreen(): void {
    this.isFs = !this.isFs;
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    setFullscreenOrientation(ctx, this.isFs);
    hilog.info(DOMAIN, TAG, 'panel: fullscreen -> %{public}s', this.isFs.toString());
  }

  /* System back (2026-12-22): fullscreen exits first, then the page goes back. */
  onBackPress(): boolean {
    if (this.isFs) {
      this.toggleFullscreen();
      return true;
    }
    return false;
  }

  aboutToAppear(): void {
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (ctx && ctx.filesDir) {
      const dst = ctx.filesDir + '/golden.mp4';
      if (!fs.accessSync(dst)) {
        const data = ctx.resourceManager.getRawFileContentSync('golden.mp4');
        const file = fs.openSync(dst, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
        fs.writeSync(file.fd, data.buffer as ArrayBuffer);
        fs.closeSync(file.fd);
      }
      this.fixture = dst;
    }
  }

  build() {
    Stack() {
      /* Background layer only — expanded under the system bars (immersive); the content
       * stays inside the safe area. */
      Column()
        .width('100%').height('100%')
        .linearGradient({ angle: 180, colors: D_BG })
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])

      Column() {
        if (!this.isFs) {
        Row({ space: 12 }) {
        Column() {
          Image($r('app.media.ic_cy_back')).width(18).height(18).fillColor(D_TXT)
        }
        .width(38).height(38).borderRadius(12).backgroundColor(D_PANEL_HI)
        .justifyContent(FlexAlign.Center)
        .border({ width: 1, color: D_LINE })
        .onClick(() => router.back())

        Column({ space: 2 }) {
          Text('系统内核').fontSize(20).fontWeight(FontWeight.Bold).fontColor(D_TXT)
          Text('AVPlayer · 显式钉住 kernel:"system"').fontSize(12).fontColor(D_MUTED)
        }
        .alignItems(HorizontalAlign.Start)

        Blank()

        Text('Kernel A').fontSize(11).fontColor(D_ACCENT)
          .padding({ left: 10, right: 10, top: 5, bottom: 5 })
          .borderRadius(999).backgroundColor('#2E3ddc97')
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 10, bottom: 6 })

      Text(this.status).fontSize(12).fontColor(D_MUTED)
        .width('100%').padding({ left: 16, right: 16, bottom: 10 }).maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        }

      Column() {
        Column() {
          /* kernel:'system' → resolveKernel returns AVPlayerCore unconditionally. */
          PlayerView({ src: this.fixture, autoplay: true, kernel: 'system', title: 'System kernel',
            controller: this.viewCtrl,
            /* Decode is the SDK's built-in chip.  On kernel A (AVPlayer) it stays usable (the
             * hwdecode module is bundled) but the toggle honestly reports that AVPlayer manages
             * its own decode — the preference is recorded, not applied to this player. */
            callbacks: {
              onFullscreen: () => { this.toggleFullscreen(); },
              /* 2026-12-22: the panel's top-left back — exit fullscreen first, else leave the page */
              onBack: () => {
                if (this.isFs) {
                  this.toggleFullscreen();
                } else {
                  router.back();
                }
              },
            } })
            .width('100%').height('100%')
        }
        .width('100%').height('100%')
        .borderRadius(this.isFs ? 0 : 18)
        .clip(true)
        .border({ width: this.isFs ? 0 : 1, color: D_LINE })
      }
      .width('100%')
      .layoutWeight(1)
      .padding({
        left: this.isFs ? 0 : 14, right: this.isFs ? 0 : 14, bottom: this.isFs ? 0 : 16,
      })
    }
    .width('100%').height('100%')
      .padding({
        top: this.isFs ? 0 : px2vp(this.safeTopPx),
        bottom: this.isFs ? 0 : px2vp(this.safeBottomPx),
      })
      }
    .width('100%').height('100%')
  }
}