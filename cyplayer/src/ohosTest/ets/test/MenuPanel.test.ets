/*
 * Task 3.3's tests — the ui-layer spec's 更多设置面板 scenarios, run against MenuModel (the
 * pure logic; MenuPanel.ets states why the logic lives one floor below the pixels).
 *
 *   宿主自定义菜单项 — two custom entries (each with an action), one with sub-items → two
 *     first-level items, click enters the second level, actions fire individually.  The model
 *     renders what it is GIVEN — that is the whole requirement, and the test asserts exactly
 *     that structure.
 *   面板选择清晰度 — the selection goes through the host's callback (settings-api's
 *     清晰度选择回调: the current-level callback answers which index is current) and fires
 *     immediately — 即时生效 is the action firing synchronously.  The position continuity the
 *     scenario's THEN half asks for is the SWITCH's contract, not the panel's — ClaritySwitch
 *     .test.ets owns it against the pipeline.
 *   Plus the bottom slider area (the spec's 底部滑杆区 — generic on purpose, the host wires it).
 */
import { describe, it, expect } from '@ohos/hypium';
import { MenuModel } from '../../../../Index';
import { MenuEntry, MenuSubItem, MenuSlider } from '../../../../Index';

export default function menuPanelTest() {
  describe('MenuPanel', () => {
    it('host_custom_entries_render_as_passed_and_actions_fire', 0, () => {
      const fired: string[] = [];
      const sub: MenuSubItem[] = [
        { title: 'Level A', icon: 'a', action: () => { fired.push('A'); } },
        { title: 'Level B', icon: 'b', action: () => { fired.push('B'); } },
      ];
      const entries: MenuEntry[] = [
        { title: 'Screenshot', icon: 's', action: () => { fired.push('shot'); } },
        { title: 'Clarity', icon: 'c', subItems: sub, subTitle: 'Choose clarity' },
      ];
      const m = new MenuModel();
      m.setEntries(entries);
      expect(m.entries.length).assertEqual(2);              /* 一级两项，按传入结构 */
      expect(m.click(0)).assertEqual('fired');              /* a leaf fires its own action */
      expect(fired.join(',')).assertEqual('shot');
      expect(m.click(1)).assertEqual('entered');            /* the entry with sub-items ENTERS */
      expect(m.openIndex).assertEqual(1);
      m.clickSub(1, 1);                                     /* 动作各自触发 */
      expect(fired.join(',')).assertEqual('shot,B');
    })

    it('clarity_selection_fires_the_host_callback_immediately', 0, () => {
      const fired: string[] = [];
      let current = 0;
      const m = new MenuModel();
      m.setCurrentCallback(() => current);                  /* settings-api: the host answers
                                                               which index is current */
      const entries: MenuEntry[] = [
        { title: 'Clarity', icon: 'c', subTitle: 'Choose clarity', subItems: [
          { title: 'Low', icon: 'l', action: () => { current = 0; fired.push('low'); } },
          { title: 'High', icon: 'h', action: () => { current = 1; fired.push('high'); } },
        ] },
      ];
      m.setEntries(entries);
      expect(m.currentLevel()).assertEqual(0);
      m.click(0);
      m.clickSub(0, 1);                                     /* select another clarity level */
      expect(fired.join(',')).assertEqual('high');          /* 即时生效 — fired synchronously */
      expect(m.currentLevel()).assertEqual(1);              /* the host's answer moved with it */
    })

    it('the_slider_area_fires_the_host_on_change', 0, () => {
      const fired: number[] = [];
      const m = new MenuModel();
      const s: MenuSlider = { min: 0, max: 100, value: 50, onChange: (v: number) => { fired.push(v); } };
      m.setSlider(s);
      m.slide(80);
      expect(fired.join(',')).assertEqual('80');
      expect(m.slider ? m.slider.value : -1).assertEqual(80);
    })
  })
}
