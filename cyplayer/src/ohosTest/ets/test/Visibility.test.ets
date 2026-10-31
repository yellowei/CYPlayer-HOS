/*
 * Task 4.2 — the 可见性驱动策略 requirement's scenarios, run on the pure model (the house
 * split: the model is tested here; the list component's thin wiring rides with the demo).
 * The spec's scenarios verbatim: 进入可视区回调 / 边沿触发不重复 (20 frames, one enter) /
 * 嵌套交集 (inner visible, outer cell scrolled out -> leave, never an enter).
 */
import { describe, it, expect } from '@ohos/hypium';
import { VisibilityModel } from '../../../../Index';

export default function visibilityTest() {
  describe('Visibility', () => {
    it('enter_callback_fires_on_visible', 0, () => {
      const got: string[] = [];
      const m = new VisibilityModel();
      m.cb = (id: number, enter: boolean) => { got.push(id + ':' + (enter ? 'enter' : 'leave')); };
      m.register(1);
      m.setVisible(1, true);
      expect(got.join(',')).assertEqual('1:enter');
    })

    it('edge_triggered_no_repeat_over_20_frames', 0, () => {
      const got: string[] = [];
      const m = new VisibilityModel();
      m.cb = (id: number, enter: boolean) => { got.push(id + ':' + (enter ? 'enter' : 'leave')); };
      m.register(1);
      m.setVisible(1, true);
      for (let i = 0; i < 20; i++)
        m.setVisible(1, true);          /* the framework re-affirms; the model must not re-fire */
      expect(got.length).assertEqual(1);
      expect(got[0]).assertEqual('1:enter');
    })

    it('nested_intersection_inner_visible_outer_out_is_leave_not_enter', 0, () => {
      const got: string[] = [];
      const m = new VisibilityModel();
      m.cb = (id: number, enter: boolean) => { got.push(id + ':' + (enter ? 'enter' : 'leave')); };
      /* The spec's scenario: the player (10) rides carrier cell (20).  Both visible -> the
       * AND is true -> enter.  The cell scrolls out while the player stays inner-visible ->
       * the AND flips false -> LEAVE, and no enter is emitted while the cell is out. */
      m.setParent(10, 20);
      m.setVisible(20, true);           /* the cell visible; the player's own state is still
                                           false -> no event yet */
      m.setVisible(10, true);           /* both true -> the AND edge -> enter */
      m.setVisible(20, false);          /* the cell out -> leave */
      expect(got.join(',')).assertEqual('10:enter,10:leave');
    })

    it('nested_player_under_an_out_cell_never_enters', 0, () => {
      const got: string[] = [];
      const m = new VisibilityModel();
      m.cb = (id: number, enter: boolean) => { got.push(id + ':' + (enter ? 'enter' : 'leave')); };
      m.setParent(11, 21);              /* carrier cell 21 is not visible */
      m.setVisible(11, true);           /* inner visible, outer out -> AND false -> no event */
      expect(got.length).assertEqual(0);
      m.setVisible(21, true);           /* the cell comes in -> the AND flips true -> enter */
      expect(got.join(',')).assertEqual('11:enter');
    })

    it('non_nested_answers_to_its_own_state_alone', 0, () => {
      const got: string[] = [];
      const m = new VisibilityModel();
      m.cb = (id: number, enter: boolean) => { got.push(id + ':' + (enter ? 'enter' : 'leave')); };
      m.register(7);
      m.setVisible(7, true);
      m.setVisible(7, false);
      expect(got.join(',')).assertEqual('7:enter,7:leave');
    })
  })
}
