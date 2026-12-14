/*
 * Task 5.4 (split-cyffmpeg-engine, D4) — the FFmpeg-kernel demo page.
 *
 * THE POINT OF THIS PAGE IS THE IMPORT LINE.  `import '@cy/harmonyos-ffmpeg'` is a side-effect
 * import: the engine package's Index runs registerKernel('ffmpeg', ...) on load (task 3.5), so by
 * the time this page's PlayerView is constructed, resolveKernel('') finds a registered engine and
 * hands back kernel B.  The page asks for nothing — the optionality default does the work, which
 * is exactly the consumer experience the split exists for: install the engine, get kernel B for
 * free, change no call site.
 *
 * Contrast KernelSystem.ets, which pins kernel:'system' and gets kernel A regardless of whether
 * the engine is registered.  Both pages autoplay the same staged sample; the hilog tells them
 * apart — kernel B logs the native render path (render draw), kernel A logs "kernel A state".
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { PlayerView, isKernelRegistered } from '@cy/harmonyos-ffmpeg-player';
import '@cy/harmonyos-ffmpeg';   /* ← the engine self-registers kernel B on this import */

const DOMAIN = 0xC123;
const TAG = 'cyplayer-demo';

@Entry
@Component
struct KernelFFmpeg {
  @State status: string = '(kernel B — engine self-registered, default resolution)';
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
    /* Demo-side probe (not public surface): confirm the engine registered before the view builds. */
    hilog.info(DOMAIN, TAG, '5.4 KernelFFmpeg page: engine registered=%{public}s',
      String(isKernelRegistered('ffmpeg')));
  }

  build() {
    Column() {
      Text('FFmpeg kernel — kernel B').fontSize(16).margin(8)
      Text(this.status).fontSize(12).fontColor('#666666').margin({ bottom: 8 })
      /* No kernel prop: the optionality default resolves to the registered engine (B). */
      PlayerView({ src: this.fixture, autoplay: true, title: 'FFmpeg kernel' })
        .width('100%').layoutWeight(1)
      Button('back').margin(8).onClick(() => router.back())
    }
    .width('100%').height('100%')
  }
}