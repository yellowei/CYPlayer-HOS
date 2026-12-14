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
import { PlayerView } from '@cy/harmonyos-ffmpeg-player';

const DOMAIN = 0xC123;
const TAG = 'cyplayer-demo';

@Entry
@Component
struct KernelSystem {
  @State status: string = '(kernel A — AVPlayer, pinned via kernel:"system")';
  private fixture: string = '';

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
    Column() {
      Text('System kernel — kernel A').fontSize(16).margin(8)
      Text(this.status).fontSize(12).fontColor('#666666').margin({ bottom: 8 })
      /* kernel:'system' → resolveKernel returns AVPlayerCore unconditionally. */
      PlayerView({ src: this.fixture, autoplay: true, kernel: 'system', title: 'System kernel' })
        .width('100%').layoutWeight(1)
      Button('back').margin(8).onClick(() => router.back())
    }
    .width('100%').height('100%')
  }
}