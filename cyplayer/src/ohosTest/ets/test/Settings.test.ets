/*
 * Task 2.7's settings test — D8's mechanism, verified: per-instance settings, global defaults,
 * propagation strictly one-way (global -> instance), and explicit overrides that neither leak
 * between instances nor write back to the global.  The spec's verification line names exactly
 * three things — dual instances do not overwrite each other, the global propagates to
 * non-overridden items, no write-back — and each is an assertion below.
 *
 * Pure model, no native: these instances never own native (PlayerCore.ets's header), which is
 * exactly the dual-instance shape 2.8 will need and needs no second native instance to test.
 *
 * One test, not three, on purpose: the scenario is a SEQUENCE — the global change must land
 * after A's override for the propagation assertion to mean anything — and splitting it would
 * hang that order on hypium's test ordering instead on the code.
 *
 * The thread contract (settings-api: the settings callback may not run on the main thread) is
 * documentation, not an assertion — on HarmonyOS the threadsafe function IS the main JS thread
 * (D7), and asserting "not on some thread" in a single-threaded test process would assert
 * nothing.  The callback firing at all is asserted here.
 */
import { describe, it, expect } from '@ohos/hypium';
import { PlayerCore, setGlobalDefault, getGlobalDefaults } from '../../../../Index';

export default function settingsTest() {
  describe('Settings', () => {
    it('dual_instances_and_global_defaults_keep_their_hands_off_each_other', 0, () => {
      const a = new PlayerCore();
      const b = new PlayerCore();
      const aCb: string[] = [];
      const bCb: string[] = [];
      a.onSettingsChange((k: string, v: number | boolean | string) => { aCb.push(k + '=' + String(v)); });
      b.onSettingsChange((k: string, v: number | boolean | string) => { bCb.push(k + '=' + String(v)); });

      /* The shipped defaults, on both instances. */
      expect(a.setting('speed')).assertEqual(1.0);
      expect(b.setting('speed')).assertEqual(1.0);

      /* A's explicit override: B never sees it, the global never hears about it. */
      a.setSetting('speed', 2.0);
      expect(a.setting('speed')).assertEqual(2.0);
      expect(b.setting('speed')).assertEqual(1.0);
      expect(getGlobalDefaults().speed).assertEqual(1.0);   /* no write-back */
      expect(aCb.join(',')).assertEqual('speed=2');
      expect(bCb.length).assertEqual(0);

      /* B overrides a different key — A stays at the default for THAT one.  hardwareDecode
       * defaults to true (the hardware main path); B forces software, A keeps the default. */
      b.setSetting('hardwareDecode', false);
      expect(b.setting('hardwareDecode')).assertFalse();
      expect(a.setting('hardwareDecode')).assertTrue();

      /* The global moves.  It propagates to the NON-overridden instance immediately — and
       * B's callback list already holds B's OWN explicit set (setSetting notifies too; the
       * settings-api callback exists for exactly that). */
      setGlobalDefault('speed', 1.5);
      expect(b.setting('speed')).assertEqual(1.5);
      expect(bCb.join(',')).assertEqual('hardwareDecode=false,speed=1.5');
      /* ...and does not touch the explicit override — D8's one-way rule, the half that
       * protects the instance FROM the global. */
      expect(a.setting('speed')).assertEqual(2.0);
      expect(aCb.join(',')).assertEqual('speed=2');   /* A's callback fired once: its own set */

      /* The buffer window through the same mechanism — the mechanism is the thing under test,
       * and the settings-api spec's prepare-time rule (these three take effect before
       * prepare) is PlayerCore.ets's honest comment, not this test's promise. */
      a.setSetting('bufferMaxS', 3);
      expect(a.setting('bufferMaxS')).assertEqual(3);
      expect(b.setting('bufferMaxS')).assertEqual(0);
      setGlobalDefault('bufferMaxS', 2);
      expect(b.setting('bufferMaxS')).assertEqual(2);
      expect(a.setting('bufferMaxS')).assertEqual(3);   /* the override holds */
    })
  })
}
