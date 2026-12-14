/*
 * The consumer fixture (openspec change sdk-consumer, 6.1/6.2).
 *
 * Everything here is public API from @cy/harmonyos-ffmpeg-player — this project has no
 * source path into the player repo, no probe, no Internal.ets.  Three things the
 * change's acceptance asks for, on one page:
 *
 *   1. local playback   — golden.mp4 shipped in rawfile, staged into filesDir
 *   2. network playback — one http source (a text field: the default is a local server)
 *   3. list scroll-back — six items, play on enter / stop on leave, cachedCount(1)
 *
 * Since task 4.1 the page is assembled from <PlayerView>: the fixture's job is to prove
 * the COMPONENT travels in the packaged .har (XComponent, panel, gestures, loading,
 * subtitles and the recycling contract are all inside it).  The page keeps only what a
 * host actually owns: the sources, the buttons, and "which items are on screen".
 */
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { PlayerView, PlayerViewController, PlayerState, stateName, redactUrl } from '@cy/harmonyos-ffmpeg-player';
/* Full-profile kernel: importing the engine runs its Index.ets, which self-registers
 * 'ffmpeg' — so PlayerView's default resolution picks kernel B (FFmpeg) over A.  This is
 * the whole point of the optional engine package: a consumer that installs it gets FFmpeg
 * without touching the player's own resolution logic. */
import '@cy/harmonyos-ffmpeg';

const DOMAIN = 0xC0DE;
const TAG = 'har-consumer';
/* The default network source is a local HTTP server (the emulator reaches the host
 * at 10.0.2.2; on a real device put the host's LAN address here instead).  It is a
 * text field, not a constant, because a public URL is the wrong default for this
 * machine: DNS here resolves googleapis to 198.18.0.251 and the open blocks. */
const DEFAULT_NET_URL: string = 'http://10.0.2.2:8123/golden.mp4';

class Rows implements IDataSource {
  private total: number = 6;
  private listeners: DataChangeListener[] = [];

  totalCount(): number { return this.total; }
  getData(i: number): number { return i; }

  registerDataChangeListener(l: DataChangeListener): void {
    if (this.listeners.indexOf(l) < 0)
      this.listeners.push(l);
  }
  unregisterDataChangeListener(l: DataChangeListener): void {
    const i = this.listeners.indexOf(l);
    if (i >= 0)
      this.listeners.splice(i, 1);
  }
}

@Entry
@Component
struct Index {
  @State status: string = 'ready';
  @State localPath: string = '';
  @State netUrl: string = DEFAULT_NET_URL;
  /* The single player's source.  The component re-opens when this changes, so the
   * buttons below are the whole "which source" policy. */
  @State singleSrc: string = '';
  @State vis: boolean[] = [false, false, false, false, false, false];

  private singleCtrl: PlayerViewController = new PlayerViewController();
  private rows: Rows = new Rows();

  aboutToAppear(): void {
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    if (ctx && ctx.filesDir) {
      const dst = ctx.filesDir + '/golden.mp4';
      if (!fs.accessSync(dst)) {
        const data = ctx.resourceManager.getRawFileContentSync('golden.mp4');
        const file = fs.openSync(dst, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
        fs.writeSync(file.fd, data.buffer as ArrayBuffer);
        fs.closeSync(file.fd);
      }
      this.localPath = dst;
    }
    this.status = 'local fixture: ' + (this.localPath ? 'ok' : 'MISSING');
    /* Autoplay the single player on launch so the state callback logs the kernel-B walk
     * without needing a uitest click.  netUrl exercises the NETWORK path (the range server
     * serves golden.mp4 with Range support); the list below still plays the local source. */
    this.singleSrc = this.netUrl;
    /* The 5.3 export, exercised from a real consumer: a URL with a password must come back
     * masked.  If the packed HAR lost redactUrl, this file does not compile. */
    hilog.info(DOMAIN, TAG, 'redactUrl %{public}s',
      redactUrl('sftp://cyp:cyp-pass@10.0.2.2:2222/golden.mp4'));
  }

  private setVisible(i: number, v: boolean): void {
    if (this.vis[i] === v)
      return;
    const next: boolean[] = this.vis.slice();
    next[i] = v;
    this.vis = next;
    this.status = 'item ' + i + (v ? ': playing (enter edge)' : ': stopped (leave edge)');
    hilog.info(DOMAIN, TAG, 'item %{public}d %{public}s', i, v ? 'ENTER' : 'LEAVE');
  }

  build() {
    Column() {
      Text('@cy/harmonyos-ffmpeg-player — HAR consumer').fontSize(15).margin(6)
      Text(this.status).fontSize(12).fontColor('#666666').margin({ bottom: 6 })

      /* Assertions 1 and 2: one component, two sources.  defaultInstance is safe on this
       * page — it is the only player outside the list (one process-default holder). */
      PlayerView({
        src: this.singleSrc,
        defaultInstance: true,
        autoplay: true,
        controller: this.singleCtrl,
        callbacks: {
          onStateChange: (s: PlayerState) => {
            hilog.info(DOMAIN, TAG, 'single state -> %{public}s', stateName(s));
            this.status = 'single: ' + stateName(s);
          },
          onEvent: (type: string, code: number, message: string) => {
            if (type === 'error' || type === 'prepared')
              hilog.info(DOMAIN, TAG, 'event %{public}s (%{public}d): %{public}s', type, code, message);
            if (type === 'error')
              this.status = 'event error (' + code + '): ' + message;
          },
        },
      })
        .width('100%').height(200)

      Row({ space: 8 }) {
        Button('local').onClick(() => { this.singleSrc = this.localPath; })
        Button('network').onClick(() => { this.singleSrc = this.netUrl; })
        Button('stop').onClick(() => { this.singleCtrl.stop(); })
      }
      .margin(6)

      TextInput({ text: this.netUrl, placeholder: 'http(s) source' })
        .onChange((v: string) => { this.netUrl = v; })
        .fontSize(12).margin({ left: 8, right: 8 })

      Divider()

      /* Assertion 3: the list.  `active` is the whole recycling contract — false stops and
       * releases the surface, true re-binds and re-opens the same source at the survived
       * position.  The page only answers "is this item on screen". */
      List() {
        LazyForEach(this.rows, (i: number) => {
          ListItem() {
            Column() {
              Text('item ' + i).fontSize(13).fontColor('#CC0000').margin(3)
              PlayerView({ src: this.localPath, active: this.vis[i], title: 'item ' + i })
                .width('100%').height(200)
            }
          }
          /* The leave signal has to be the ratio callback, not onDisAppear: measured on
           * the emulator 2026-12-05, a LazyForEach item that scrolled out fired no
           * onDisAppear at all (five ENTERs, zero LEAVEs), so the live set only grew. */
          .onVisibleAreaChange([0.0, 1.0], (isExpanding: boolean, ratio: number) => {
            this.setVisible(i, ratio > 0.0);
          })
        }, (i: number) => 'item_' + i)
      }
      .width('100%').layoutWeight(1)
      /* Without a cache the cache range mounts too and the policy plays offscreen items;
       * with a large cache the teardown rebuilds the whole list. 1 is the number that
       * page settled on. */
      .cachedCount(1)
    }
    .width('100%').height('100%')
  }
}
