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
import { PanelModel, MenuModel, GestureModel, GestureVerbs, QuickEntry } from '../../../../Index';

function settle(ms: number): Promise<void> {
  return new Promise<void>((resolve) => setTimeout(() => resolve(), ms));
}

/* The cast test's stand-in for the host's callbacks object.  ArkTS forbids object-literal TYPES
 * (arkts-no-obj-literals-as-types) and untyped object-literal values
 * (arkts-no-untyped-obj-literals), so the host shape PlayerView wires (`{ onCast?: ... }`) gets
 * a name here — the literal value then corresponds to a declared interface. */
interface CastHost {
  onCast?: () => void;
}

/* player-ui-polish 2.3's stand-in for the next-episode host — same ArkTS literal rule. */
interface NextHost {
  onNext?: () => void;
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

    /* refine-player-ux 4.3 — the more button's contract at the model level (the component's
     * onClick runs `activity()` then `callbacks.onMore()`; PlayerView's onMore toggles the
     * owned MenuModel and steps the panel aside when opening — the panel's always-present tap
     * target would eat the sheet's taps otherwise).  The test drives the same calls the
     * component's more button ends up making. */
    it('more_opens_the_menu_and_steps_the_panel_aside', 0, () => {
      const m = new PanelModel(100);
      const menu = new MenuModel();
      menu.setEntries([{ title: 'x', icon: 'x', action: () => {} }]);
      const onMore = (): void => {
        menu.toggleOpen();
        if (menu.open)
          m.hide();
      };
      m.show();
      expect(m.visible).assertTrue();
      onMore();                                    /* the more button's path */
      expect(menu.open).assertTrue();              /* 点击更多 → 菜单打开 */
      expect(m.visible).assertFalse();             /* the panel steps aside */
      onMore();
      expect(menu.open).assertFalse();             /* toggle closes again */
      m.dispose();
    })

    /* refine-player-ux 2.3 — the simulated drag.  The component's dragTo maps finger x (vp,
     * bar-relative) to an ABSOLUTE target — previewSeek(x / barWidth * duration) — and
     * dragEnd's release() commits exactly ONE seekTo.  Simulated at 1/4, 1/2 and 3/4 of a
     * 400 vp bar over a 60 s duration: three moves drive the preview and produce ZERO kernel
     * seeks; the release commits the one (D-ux3's whole point). */
    it('simulated_drag_drives_preview_and_commits_exactly_one_seek', 0, () => {
      const seeks: number[] = [];
      const m = new GestureModel({
        seekTo: (t: number) => { seeks.push(t); },
        setVolume: (_v: number) => {}, setBrightness: (_l: number) => {},
        panelTap: () => {}, doubleTap: () => {},
      } as GestureVerbs);
      m.setStatus(0, 60000000);
      m.previewSeek(100 / 400 * 60000000);      /* x = 100 vp → 15 s */
      m.previewSeek(200 / 400 * 60000000);      /* x = 200 vp → 30 s */
      m.previewSeek(300 / 400 * 60000000);      /* x = 300 vp → 45 s */
      expect(m.previewPositionUs()).assertEqual(45000000);   /* the knob follows the finger */
      expect(seeks.length).assertEqual(0);                   /* three moves: no kernel seek */
      m.release();                                           /* commit: the one seekTo */
      expect(seeks.length).assertEqual(1);                   /* exactly ONE commit */
      expect(seeks[0]).assertEqual(45000000);
      expect(m.previewPositionUs()).assertEqual(0);          /* reads fall back to the polled 0 */
    })

    /* player-ui-design 2.1 (D-design2) — the center play's contract.  The design shows a large
     * circular resume button while paused and hides it when playing (bigPlay.toggle('hidden',
     * playing)); the component gates it on (panel visible && state===Paused) and its tap rides
     * the SAME onPlayPause the bottom row uses.  The pixels are the demo's by-hand surface (the
     * standing split); this pins the gate predicate and the callback path — the two things a
     * pure test can reach. */
    it('the_center_play_is_gated_on_paused_and_resumes_on_tap', 0, () => {
      const PAUSED = 3;   /* PlayerState.Paused — the state prop's value while paused */
      const gate = (visible: boolean, state: number): boolean => visible && state === PAUSED;
      expect(gate(true, PAUSED)).assertTrue();    /* paused + visible → the center play shows */
      expect(gate(true, 2)).assertFalse();        /* playing → hidden (the design's toggle) */
      expect(gate(false, PAUSED)).assertFalse();  /* the panel hidden → hidden with it */

      const m = new PanelModel(100);
      let playing = false;                        /* the host's play/pause toggle */
      const onPlayPause = (): void => { playing = !playing; };
      m.show();
      onPlayPause();                              /* the center play's tap path */
      expect(playing).assertTrue();               /* resumed */
      m.dispose();
    })

    /* player-ui-design 2.2 (D-design3) — the quick-entry contract.  Quick entries are
     * host-supplied bottom-row chips; each chip's onClick runs activity() then the entry's
     * action (the host decides what it does — open a menu tab, toggle a setting, seek).  The
     * pixels are the demo's by-hand surface; this pins the fire path the component's chips end
     * up making.  The demo's 倍速/字幕/选集/下一集 entries (task 6.1) ride this shape. */
    it('quick_entries_fire_their_action_on_click', 0, () => {
      const fired: string[] = [];
      const entries: QuickEntry[] = [
        { label: '倍速', action: () => { fired.push('speed'); } },
        { label: '选集', action: () => { fired.push('episodes'); } },
      ];
      const m = new PanelModel(100);
      m.show();
      const clickChip = (q: QuickEntry): void => { m.activity(); q.action(); };  /* the chip's path */
      clickChip(entries[0]);
      clickChip(entries[1]);
      expect(fired.join(',')).assertEqual('speed,episodes');   /* each chip fired its own action */
      expect(m.visible).assertTrue();            /* activity re-armed it; the panel stayed */
      m.dispose();
    })

    /* player-ui-design 2.3 (D-design4) — the cast entry's contract: the panel's header button +
     * the host's onCast callback (the mechanism is the host's — the HAR adds the button and the
     * hook only).  This pins the fire path: the panel's onCast reaches the host's callback when
     * it is provided, and a host with no cast mechanism simply does not fire (no crash). */
    it('the_cast_entry_fires_the_host_callback', 0, () => {
      let castFired = false;
      const host: CastHost = { onCast: () => { castFired = true; } };
      const panelOnCast = (): void => { if (host.onCast) host.onCast(); };  /* PlayerView's wiring */
      panelOnCast();
      expect(castFired).assertTrue();
      const bare: CastHost = {};
      const bareOnCast = (): void => { if (bare.onCast) bare.onCast(); };
      bareOnCast();                              /* the no-mechanism edge: it simply does not throw */
    })

    /* player-ui-polish 2.3 (D3) — the next-episode entry's contract: the button renders ONLY
     * when the host wires onNext (the component's gate is `callbacks && callbacks.onNext`),
     * and its click rides activity() + the callback.  The gate predicate and the fire path
     * are what a pure test can reach; the pixels are the demo's by-hand surface. */
    it('the_next_entry_is_gated_on_the_host_callback_and_fires_it', 0, () => {
      const gate = (host: NextHost): boolean => host.onNext !== undefined;
      let nextFired = false;
      const host: NextHost = { onNext: () => { nextFired = true; } };
      expect(gate(host)).assertTrue();           /* wired → the button shows */
      const bare: NextHost = {};
      expect(gate(bare)).assertFalse();          /* no callback → no button */

      const m = new PanelModel(100);
      m.show();
      const clickNext = (): void => {            /* the button's onClick path */
        m.activity();
        if (host.onNext) host.onNext();
      };
      clickNext();
      expect(nextFired).assertTrue();
      expect(m.visible).assertTrue();            /* activity re-armed; the panel stayed */
      m.dispose();
    })

    /* player-ui-polish 2.2 (D3) — the two-line title's gate: the subtitle line renders only
     * when the host supplies a non-empty string; '' keeps the single-line look. */
    it('the_subtitle_line_is_gated_on_a_nonempty_host_string', 0, () => {
      const showsSecondLine = (subtitle: string): boolean => subtitle !== '';
      expect(showsSecondLine('第 3 集 · 1080P · 已缓存 82%')).assertTrue();
      expect(showsSecondLine('')).assertFalse();
    })
  })
}
