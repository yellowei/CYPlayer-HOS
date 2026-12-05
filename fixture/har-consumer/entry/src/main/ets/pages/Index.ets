/*
 * The consumer fixture (openspec change sdk-consumer, 6.1/6.2).
 *
 * Everything here is public API from @cy/harmonyos-player — this project has no
 * source path into the player repo, no probe, no Internal.ets.  Three things the
 * change's acceptance asks for, on one page:
 *
 *   1. local playback   — golden.mp4 shipped in rawfile, staged into filesDir
 *   2. network playback — one https source
 *   3. list scroll-back — six items, play on enter / stop on leave, cachedCount(1)
 *
 * The list's policy is the integrator's, as the library's spec says it must be:
 * VisibilityModel is fed by the XComponent mount edges, and this page decides what
 * a visible item means.
 */
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { PlayerCore, PlayerState, stateName, VisibilityModel } from '@cy/harmonyos-player';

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

  private single: PlayerCore = new PlayerCore();
  private singleCtrl: XComponentController = new XComponentController();
  private singleBound: boolean = false;

  private rows: Rows = new Rows();
  private model: VisibilityModel = new VisibilityModel();
  private players: Map<number, PlayerCore> = new Map<number, PlayerCore>();
  private ctrls: Map<number, XComponentController> = new Map<number, XComponentController>();

  aboutToAppear(): void {
    this.single.onEvent((type: string, code: number, message: string) => {
      hilog.info(DOMAIN, TAG, 'event %{public}s (%{public}d): %{public}s', type, code, message);
      /* buffered/progress fire constantly; only the edges are worth a status line */
      if (type === 'buffered' || type === 'progress')
        return;
      this.status = 'event ' + type + ' (' + code + '): ' + message;
    });
    this.model.cb = (id: number, enter: boolean) => {
      if (enter)
        this.playItem(id);
      else
        this.stopItem(id);
    };
    for (let i = 0; i < 6; i++)
      this.model.register(i);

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
  }

  aboutToDisappear(): void {
    this.stopSingle();
    for (let i = 0; i < 6; i++)
      this.stopItem(i);
  }

  /* ---- the single player (assertions 1 and 2) ---- */

  private bindSingle(): void {
    if (this.singleBound)
      return;
    try {
      const rect = this.singleCtrl.getXComponentSurfaceRect();
      this.single.bind(this.singleCtrl.getXComponentSurfaceId(), rect.surfaceWidth, rect.surfaceHeight);
      this.singleBound = true;
    } catch (e) {
      this.status = 'bind failed: ' + (e as Error).message;
    }
  }

  private startWith(url: string, what: string): void {
    if (!url) {
      this.status = what + ': no source';
      return;
    }
    this.bindSingle();
    if (!this.singleBound)
      return;
    this.single.stop();
    this.single.reset();          /* Stopped -> Idle: the machine's reuse edge */
    this.single.prepare(url, 0);
    this.single.play();
    this.status = what + ': ' + stateName(this.single.getState());
    hilog.info(DOMAIN, TAG, '%{public}s -> %{public}s', what, this.status);
  }

  private stopSingle(): void {
    if (!this.singleBound)
      return;
    this.single.stop();
    this.single.reset();
    this.status = 'single: stopped';
  }

  /* ---- the list (assertion 3) ---- */

  private ctrlFor(i: number): XComponentController {
    let c = this.ctrls.get(i);
    if (!c) {
      c = new XComponentController();
      this.ctrls.set(i, c);
    }
    return c;
  }

  private playItem(i: number): void {
    if (!this.localPath || this.players.has(i))
      return;
    const core = new PlayerCore();
    this.players.set(i, core);
    const ctrl = this.ctrlFor(i);
    try {
      const rect = ctrl.getXComponentSurfaceRect();
      core.bind(ctrl.getXComponentSurfaceId(), rect.surfaceWidth, rect.surfaceHeight);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'item %{public}d bind skipped: %{public}s', i, (e as Error).message);
      this.players.delete(i);
      return;
    }
    core.prepare(this.localPath, 0);
    core.play();
    this.status = 'item ' + i + ': playing (enter edge)';
    hilog.info(DOMAIN, TAG, 'item %{public}d ENTER', i);
  }

  private stopItem(i: number): void {
    const core = this.players.get(i);
    if (!core)
      return;
    core.stop();
    core.unbind();
    core.destroy();
    this.players.delete(i);
    this.status = 'item ' + i + ': stopped (leave edge)';
    hilog.info(DOMAIN, TAG, 'item %{public}d LEAVE', i);
  }

  build() {
    Column() {
      Text('@cy/harmonyos-player — HAR consumer').fontSize(15).margin(6)
      Text(this.status).fontSize(12).fontColor('#666666').margin({ bottom: 6 })

      XComponent({ id: 'single_surface', type: XComponentType.SURFACE, controller: this.singleCtrl })
        .width('100%').height(200)
        .onLoad(() => this.bindSingle())

      Row({ space: 8 }) {
        Button('local').onClick(() => this.startWith(this.localPath, 'local'))
        Button('network').onClick(() => this.startWith(this.netUrl, 'network'))
        Button('stop').onClick(() => this.stopSingle())
      }
      .margin(6)

      TextInput({ text: this.netUrl, placeholder: 'http(s) source' })
        .onChange((v: string) => { this.netUrl = v; })
        .fontSize(12).margin({ left: 8, right: 8 })

      Divider()

      List() {
        LazyForEach(this.rows, (i: number) => {
          ListItem() {
            Column() {
              Text('item ' + i).fontSize(13).fontColor('#CC0000').margin(3)
              XComponent({ id: 'item_surface_' + i, type: XComponentType.SURFACE, controller: this.ctrlFor(i) })
                .width('100%').height(200)
            }
          }
          /* The leave signal has to be the ratio callback, not onDisAppear: measured
           * on the emulator 2026-12-05, a LazyForEach item that scrolled out fired no
           * onDisAppear at all (five ENTERs, zero LEAVEs), so the live set only grew.
           * onVisibleAreaChange is the API that actually reports membership. */
          .onVisibleAreaChange([0.0, 1.0], (isExpanding: boolean, ratio: number) => {
            this.model.setVisible(i, ratio > 0.0);
          })
        }, (i: number) => 'item_' + i)
      }
      .width('100%').layoutWeight(1)
      /* The measured fix for the list stage's flicker: without a cache the cache
       * range mounts too and the policy plays offscreen items; with a large cache the
       * teardown rebuilds the whole list. 1 is the number that page settled on. */
      .cachedCount(1)
    }
    .width('100%').height('100%')
  }
}
