import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';

const DOMAIN: number = 0x0000;
const TAG: string = 'CYPlayer';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, 'EntryAbility onCreate');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.loadContent('pages/Index', (err: BusinessError) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, TAG, 'loadContent ok');
    });
    /* The demo pages use the player's dark theme, so make the window immersive: the page's
     * gradient runs under both system bars and the bars' content turns white.  The avoid-area
     * heights are published to the pages (AppStorage), which pad their content back inside the
     * safe area — otherwise the full-screen layout would put the header under the clock. */
    windowStage.getMainWindow((err: BusinessError, win: window.Window) => {
      if (err.code || !win) {
        hilog.warn(DOMAIN, TAG, 'getMainWindow failed: %{public}s', JSON.stringify(err));
        return;
      }
      try {
        const sys = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
        const nav = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
        AppStorage.setOrCreate('demoSafeTopPx', sys.topRect.height);
        AppStorage.setOrCreate('demoSafeBottomPx', nav.bottomRect.height);
        hilog.info(DOMAIN, TAG, 'avoid area top=%{public}d bottom=%{public}d',
          sys.topRect.height, nav.bottomRect.height);
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'getWindowAvoidArea failed: %{public}s', JSON.stringify(e));
      }
      win.setWindowLayoutFullScreen(true).then(() => {
        return win.setWindowSystemBarProperties({
          statusBarColor: '#00000000',
          statusBarContentColor: '#FFFFFF',
          navigationBarColor: '#00000000',
          navigationBarContentColor: '#FFFFFF'
        });
      }).catch((e: BusinessError) => {
        hilog.warn(DOMAIN, TAG, 'setWindowLayoutFullScreen failed: %{public}s', JSON.stringify(e));
      });
    });
  }
}