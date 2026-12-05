/*
 * Task 4.3 — the demo list page (the source project's 主打场景).  The demo IS the integrator:
 * the library exposes the visibility events (the spec forces no policy); this page implements
 * play-on-enter / stop-on-leave through them — the VisibilityModel (the library's pure model)
 * fed by the framework's visible-item callbacks (the spec's criterion: the LazyForEach visible
 * set), the model's edge announcing to the policy below.  The callback that actually reports
 * that set is onVisibleAreaChange's ratio (measured 2026-12-05; onDisAppear does not fire on
 * scroll-out).
 *
 * The players are the integrator's: created on enter, destroyed on leave — the live set stays
 * bounded to the visible set (the policy the spec assigns to the integrator).  All items play
 * the same staged fixture (golden.mp4 — the canonical golden): this page demonstrates the
 * POLICY, not media variety.  Items are 300 vp so ~2 are visible — this emulator's measured
 * capacity (~1-2 concurrent players, 4.1's records); on a real device the list shows more.
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { PlayerCore, VisibilityModel } from '@cy/harmonyos-player';

const DOMAIN = 0xC123;
const TAG = 'cyplayer-demo';

class ListData implements IDataSource {
  private total = 6;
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
struct ListDemo {
  @State status: string = '(policy: play on enter, stop on leave)';
  private data: ListData = new ListData();
  private model: VisibilityModel = new VisibilityModel();
  private players = new Map<number, PlayerCore>();
  private ctrls = new Map<number, XComponentController>();
  private fixture: string = '';

  aboutToAppear(): void {
    this.model.cb = (id: number, enter: boolean) => {
      hilog.info(DOMAIN, TAG, 'visibility: item %{public}d %{public}s', id,
        enter ? 'ENTER -> play' : 'LEAVE -> stop');
      if (enter)
        this.playItem(id);
      else
        this.stopItem(id);
    };
    /* The model announces only for REGISTERED slots (4.2's design: the events are the
     * players'; carrier cells feed the AND but never announce).  The demo's six items are
     * the players — register them. */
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
      this.fixture = dst;
    }
    this.status = 'fixture staged: ' + (this.fixture ? 'ok' : 'MISSING');
  }

  private ctrlFor(i: number): XComponentController {
    let c = this.ctrls.get(i);
    if (!c) {
      c = new XComponentController();
      this.ctrls.set(i, c);
    }
    return c;
  }

  /* The integrator's policy (the spec: the library does not force one). */
  private playItem(i: number): void {
    if (!this.fixture || this.players.has(i))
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
    core.prepare(this.fixture, 0);
    core.play();
    this.status = 'item ' + i + ': playing (enter edge)';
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
  }

  build() {
    Column() {
      Text('CYPlayer — list demo (the 主打场景)').fontSize(16).margin(8)
      Text(this.status).fontSize(12).fontColor('#666666').margin({ bottom: 8 })
      List() {
        LazyForEach(this.data, (i: number) => {
          ListItem() {
            Column() {
              Text('item ' + i).fontSize(14).fontColor('#FF0000').margin(4)
              XComponent({ id: 'demo_item_' + i, type: XComponentType.SURFACE,
                           controller: this.ctrlFor(i) })
                .width('100%').height(260)
            }
          }
          /* The membership signal is the RATIO callback, not the XComponent's mount edges:
           * measured 2026-12-05 (fixture/har-consumer) a scrolled-out LazyForEach item fired
           * no onDisAppear at all — five ENTERs, zero LEAVEs, the live set only grew — while
           * onVisibleAreaChange paired the edges and kept it at ~3.  The ListItem's onAppear
           * compiles but never fires here either (measured 2026-10-31). */
          .onVisibleAreaChange([0.0, 1.0], (_expanding: boolean, ratio: number) => {
            this.model.setVisible(i, ratio > 0.0);
          })
        }, (i: number) => 'demo_item_' + i)
      }
      .width('100%').layoutWeight(1)
      /* cachedCount(0): the mount set = the visible set — the spec's criterion exactly (the
       * XComponent's onLoad/onDisAppear fire on mount/unmount, and without this the cache
       * range mounts too and the policy plays offscreen items).  It also keeps the live set
       * at ~2 — this emulator's measured capacity (4.1's records). */
      .cachedCount(0)
      Button('back').margin(8).onClick(() => router.back())
    }
    .width('100%').height('100%')
  }
}
