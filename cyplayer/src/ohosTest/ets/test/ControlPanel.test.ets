/*
 * Task 3.1's test — the ui-layer spec's 控制面板 scenario, driven against PanelModel (the
 * show/hide/timer logic, pure — ControlPanel.ets states why the logic lives one floor below
 * the pixels).  The scenario verbatim: 面板显示后用户 3 秒无操作，随后单击画面 → 面板自动隐藏，
 * 单击后重新显示.  The 3 s is the spec's number, so the test uses the default timeout, not a
 * stubbed one — the timer is the thing under test.
 *
 * The @Component itself is verified the way the rest of the UI layer is: in the demo, by hand
 * (the panel rides the XComponent; tap, watch it hide at 3 s, tap, watch it return).
 */
import { describe, it, expect } from '@ohos/hypium';
import { PanelModel } from '../../../../Index';

function settle(ms: number): Promise<void> {
  return new Promise<void>((resolve) => setTimeout(() => resolve(), ms));
}

export default function controlPanelTest() {
  describe('ControlPanel', () => {
    it('auto_hides_after_the_timeout_and_the_click_reshows', 0, async () => {
      const m = new PanelModel();               /* the spec's 3 s default */
      m.show();
      expect(m.visible).assertTrue();
      await settle(3500);                       /* the spec's 3 s, plus slack */
      expect(m.visible).assertFalse();          /* 自动隐藏 */
      m.tap();
      expect(m.visible).assertTrue();           /* 单击后重新显示 */
      m.dispose();
    })

    it('activity_rearms_the_timer', 0, async () => {
      const m = new PanelModel();
      m.show();
      await settle(2000);
      m.activity();                             /* an interaction at 2 s — the timeout measures
                                                 * INACTIVITY, so this re-arms it */
      await settle(2000);                       /* 4 s since show, 2 s since the activity */
      expect(m.visible).assertTrue();
      await settle(1500);                       /* past 3 s since the activity now */
      expect(m.visible).assertFalse();
      m.dispose();
    })

    it('a_click_while_visible_hides', 0, async () => {
      const m = new PanelModel();
      m.show();
      m.tap();                                  /* the toggle's other edge (单击切换显隐) */
      expect(m.visible).assertFalse();
      m.dispose();
    })
  })
}
