/*
 * Task 3.5's test — the settings-api spec's 可定制项 list and the ui-layer's 加载与提示
 * requirement, driven on the pure layer (UiSettings.ets imports nothing; the components are
 * thin over it, and the rendering half is the demo's by-hand surface, as the UI layer's tests
 * have always split it).
 *
 * The task line's verification is 设置自定义图标/颜色后 UI 呈现一致 — which for this split
 * means: (1) set nothing, the resolve answers the shipped look (the defaults ARE the committed
 * components' values, restated below so a drift is a test failure, not a visual diff); (2) set
 * a custom icon/color/font, the resolve answers it; (3) D8's mechanism carries the new string
 * values — per-instance, one-way propagation, no write-back (the Settings test's shape, now
 * for the UI keys).
 *
 * The global-default test RESTORES the default it moves (iconPlay back to '▶') — UiSettings
 * runs before Settings, and Settings gets to be last because it moves globals; this test moves
 * one and puts it back.
 */
import { describe, it, expect } from '@ohos/hypium';
import { resolveUi, uiDefault, isUiKey, UI_KEYS, UiStyle, LoadingModel,
  PlayerCore, setGlobalDefault, GestureModel, GestureVerbs } from '../../../../Index';

/* The read function the resolve layer takes is the instance's own setting() — the D8 mechanism
 * already answers override-or-global, so the test wires exactly what the host wires. */
function readFrom(core: PlayerCore): (key: string) => number | boolean | string {
  return (key: string) => core.setting(key);
}

export default function uiSettingsTest() {
  describe('UiSettings', () => {
    /* (1) The contract that the shipped look is the DEFAULT look.  player-ui-polish 1.5: the
     * icon* defaults are '' — the "empty = built-in vector" convention (StyleIcon renders the
     * ic_cy_* SVG); the rest is unchanged. */
    it('the_defaults_are_the_shipped_look', 0, () => {
      const s = resolveUi(uiDefault);
      expect(s.iconBack).assertEqual('');
      expect(s.iconPlay).assertEqual('');
      expect(s.iconPause).assertEqual('');
      expect(s.iconReplay).assertEqual('');
      expect(s.iconFullscreen).assertEqual('');
      expect(s.iconMore).assertEqual('');
      expect(s.iconCast).assertEqual('');             /* player-ui-polish: the two new keys */
      expect(s.iconScreenshot).assertEqual('');
      expect(s.replayText).assertEqual('');           /* glyph only until a host names text */
      expect(s.replayFontSize).assertEqual(28);
      expect(s.progressTrackColor).assertEqual('#40FFFFFF');
      expect(s.progressPlayedColor).assertEqual('#FFFFFF');
      expect(s.progressBufferedColor).assertEqual('#80FFFFFF');
      expect(s.progressThickness).assertEqual(6);   /* refine-player-ux 2.3: thicker + rounded */
      expect(s.sliderIcon).assertEqual('');           /* the platform thumb */
      expect(s.loadingColor).assertEqual('#FFFFFF');
      expect(s.feedbackFontSize).assertEqual(14);
      expect(s.feedbackColor).assertEqual('#FFFFFF');
      expect(s.progressGesture).assertTrue();
      expect(s.longPressSpeed).assertEqual(2);       /* refine-player-ux: the three interaction defaults */
      expect(s.doubleTapStep).assertEqual(10);
      expect(s.panelStayOnPause).assertTrue();
      expect(s.accentColor).assertEqual('#3ddc97');    /* player-ui-design 1.1: the theme defaults */
      expect(s.panelBg).assertEqual('#D1171A22');
      expect(s.chipBg).assertEqual('#14FFFFFF');
      expect(s.activeBg).assertEqual('#2E3DDC97');
      expect(isUiKey('iconPlay')).assertTrue();
      expect(isUiKey('speed')).assertFalse();         /* the native keys stay PlayerCore's */
      expect(UI_KEYS.length).assertEqual(29);   /* player-ui-polish: +iconCast +iconScreenshot */
    })

    /* (2) Custom values resolve; untouched keys keep the shipped look. */
    it('custom_icon_color_font_resolve', 0, () => {
      const core = new PlayerCore();
      core.setSetting('iconPlay', '🎬');
      core.setSetting('progressPlayedColor', '#FF0000');
      core.setSetting('replayFontSize', 40);
      const s = resolveUi(readFrom(core));
      expect(s.iconPlay).assertEqual('🎬');
      expect(s.progressPlayedColor).assertEqual('#FF0000');
      expect(s.replayFontSize).assertEqual(40);
      expect(s.iconPause).assertEqual('');              /* the untouched neighbours stay built-in */
      expect(s.progressThickness).assertEqual(6);
    })

    /* (3) D8's mechanism, now carrying strings: the spec's two scenarios (覆盖仅作用于单实例 /
     * 全局默认变更即时生效且不回写) on the UI keys. */
    it('the_mechanism_carries_strings', 0, () => {
      const a = new PlayerCore();
      const b = new PlayerCore();
      const bCb: string[] = [];
      b.onSettingsChange((k: string, v: number | boolean | string) => { bCb.push(k + '=' + String(v)); });
      a.setSetting('iconPlay', 'A-icon');
      expect(a.setting('iconPlay')).assertEqual('A-icon');
      expect(b.setting('iconPlay')).assertEqual('');    /* A's override does not leak; default '' */
      setGlobalDefault('iconPlay', '🎬');               /* the global moves */
      expect(b.setting('iconPlay')).assertEqual('🎬');  /* propagates to the non-overridden */
      expect(bCb.join(',')).assertEqual('iconPlay=🎬');
      expect(a.setting('iconPlay')).assertEqual('A-icon');  /* the override stands */
      setGlobalDefault('iconPlay', '');                 /* restore for the suites after */
    })

    /* refine-player-ux 1.1 — the three interaction keys on all four switch sites, per key:
     * isUiKey accepts, the global default resolves when unset, an instance override wins,
     * and resolveUi carries the override field-by-field.  The one global move is restored. */
    it('the_three_interaction_keys_land_on_all_four_switch_sites', 0, () => {
      const keys: string[] = ['longPressSpeed', 'doubleTapStep', 'panelStayOnPause'];
      for (const k of keys) {
        expect(isUiKey(k)).assertTrue();               /* site 1: the key list */
      }
      const bare = new PlayerCore();
      expect(bare.setting('longPressSpeed')).assertEqual(2);   /* site 2: global default resolves */
      expect(bare.setting('doubleTapStep')).assertEqual(10);
      expect(bare.setting('panelStayOnPause')).assertTrue();

      const core = new PlayerCore();
      core.setSetting('longPressSpeed', 3);
      core.setSetting('doubleTapStep', 15);
      core.setSetting('panelStayOnPause', false);
      const s = resolveUi(readFrom(core));             /* site 4: resolve carries the override */
      expect(s.longPressSpeed).assertEqual(3);
      expect(s.doubleTapStep).assertEqual(15);
      expect(s.panelStayOnPause).assertFalse();

      setGlobalDefault('longPressSpeed', 4);           /* site 3: setUiDefault moves the global */
      expect(bare.setting('longPressSpeed')).assertEqual(4);
      expect(core.setting('longPressSpeed')).assertEqual(3);   /* the override stands */
      setGlobalDefault('longPressSpeed', 2);           /* restore for the suites after */
      expect(bare.setting('longPressSpeed')).assertEqual(2);
    })

    /* player-ui-design 1.1 (D-design1) — the four theme keys on all four switch sites, per key:
     * isUiKey accepts, the global default resolves to the DESIGN value when unset (an unwired host
     * ships the design look), an instance override wins, and resolveUi carries the override
     * field-by-field.  The one global move is restored. */
    it('the_theme_keys_land_on_all_four_switch_sites', 0, () => {
      const keys: string[] = ['accentColor', 'panelBg', 'chipBg', 'activeBg'];
      for (const k of keys) {
        expect(isUiKey(k)).assertTrue();               /* site 1: the key list */
      }
      const bare = new PlayerCore();
      expect(bare.setting('accentColor')).assertEqual('#3ddc97');   /* site 2: the design default */
      expect(bare.setting('panelBg')).assertEqual('#D1171A22');
      expect(bare.setting('chipBg')).assertEqual('#14FFFFFF');
      expect(bare.setting('activeBg')).assertEqual('#2E3DDC97');

      const core = new PlayerCore();
      core.setSetting('accentColor', '#FF0000');
      core.setSetting('panelBg', '#101010');
      core.setSetting('chipBg', '#222222');
      core.setSetting('activeBg', '#333333');
      const s = resolveUi(readFrom(core));             /* site 4: resolve carries the override */
      expect(s.accentColor).assertEqual('#FF0000');
      expect(s.panelBg).assertEqual('#101010');
      expect(s.chipBg).assertEqual('#222222');
      expect(s.activeBg).assertEqual('#333333');

      setGlobalDefault('accentColor', '#00FF00');      /* site 3: setUiDefault moves the global */
      expect(bare.setting('accentColor')).assertEqual('#00FF00');
      expect(core.setting('accentColor')).assertEqual('#FF0000');   /* the override stands */
      setGlobalDefault('accentColor', '#3ddc97');      /* restore for the suites after */
      expect(bare.setting('accentColor')).assertEqual('#3ddc97');
    })

    /* player-ui-polish 1.5 — the cast/screenshot keys on all four switch sites, and the
     * empty-string convention: unset resolves '' (built-in vector), a non-empty override
     * resolves to the host's glyph (the legacy customization path). */
    it('the_cast_and_screenshot_keys_land_on_all_four_switch_sites', 0, () => {
      const keys: string[] = ['iconCast', 'iconScreenshot'];
      for (const k of keys) {
        expect(isUiKey(k)).assertTrue();               /* site 1: the key list */
      }
      const bare = new PlayerCore();
      expect(bare.setting('iconCast')).assertEqual('');         /* site 2: '' = built-in */
      expect(bare.setting('iconScreenshot')).assertEqual('');

      const core = new PlayerCore();
      core.setSetting('iconCast', '📶');
      core.setSetting('iconScreenshot', '◉');
      const s = resolveUi(readFrom(core));             /* site 4: resolve carries the override */
      expect(s.iconCast).assertEqual('📶');
      expect(s.iconScreenshot).assertEqual('◉');
      expect(s.iconPlay).assertEqual('');              /* the untouched keys stay built-in */

      setGlobalDefault('iconCast', 'CAST');            /* site 3: setUiDefault moves the global */
      expect(bare.setting('iconCast')).assertEqual('CAST');
      expect(core.setting('iconCast')).assertEqual('📶');       /* the override stands */
      setGlobalDefault('iconCast', '');                /* restore for the suites after */
      expect(bare.setting('iconCast')).assertEqual('');
    })

    /* The 进度手势开关 is the settings' own veto on the seek gesture — the gate stays the
     * host's separate knob (GestureLayer.test owns that scenario). */
    it('the_progress_gesture_switch_vetoes_seek_alone', 0, () => {
      const fired: string[] = [];
      const m = new GestureModel({
        seekTo: (t: number) => { fired.push('seek:' + t); },
        setVolume: (v: number) => { fired.push('vol:' + v); },
        setBrightness: (l: number) => { fired.push('bri:' + l); },
        panelTap: () => { fired.push('tap'); },
        doubleTap: () => { fired.push('double'); },
      } as GestureVerbs);
      m.setStatus(0, 10000000);
      m.progressGesture = false;
      expect(m.swipeHorizontal(100, 1000)).assertEqual('');   /* vetoed: no feedback, no verb */
      /* Down-drag from the model's 1.0 start: 1.0 - 100/500 = 0.8 (up would clamp at 1.0). */
      expect(m.dragVertical(100, 500, 'right')).assertEqual('volume 80%');   /* the rest live */
      m.release();                       /* 松手即生效 — the volume verb fires on the release */
      expect(fired.join(',')).assertEqual('vol:0.8');
      m.progressGesture = true;
      m.swipeHorizontal(100, 1000);
      expect(fired.join(',')).assertEqual('vol:0.8');   /* the swipe previews only (D-ux3) */
      m.release();
      expect(fired.join(',')).assertEqual('vol:0.8,seek:1000000');  /* release commits the one */
    })

    /* The ui-layer 加载与提示 scenario's shape on the pure model: 缓冲 → 显示, 恢复 → 自动消失;
     * and the startup half (the spec's 起播期间显示) is the same rule through setStarting. */
    it('the_loading_model_shows_on_buffering_and_clears_on_refill', 0, () => {
      const m = new LoadingModel();
      const seen: string[] = [];
      m.onVisibleChange = (v: boolean) => { seen.push(v ? 'show' : 'hide'); };
      m.setStarting(true);
      expect(m.visible).assertTrue();                 /* 起播期间显示 */
      m.setStarting(false);                           /* first data lands */
      expect(m.visible).assertFalse();
      m.setBuffering(true);
      expect(m.visible).assertTrue();                 /* 网络波动导致缓冲 → 显示 */
      m.setBuffering(false);
      expect(m.visible).assertFalse();                /* 恢复后自动消失 */
      expect(seen.join(',')).assertEqual('show,hide,show,hide');
    })
  })
}
