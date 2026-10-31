/*
 * Task 4.4 — the concurrency ceiling, measured (spec 并发实例上限).  The ladder runs 1..3 of
 * ITS OWN instances — but the test page's list stage is an active integrator (the 4.1 stage,
 * its policy plays on bind), so the live totals at each step are the page's residents plus
 * the ladder's — measured 2026-10-31: the page holds ~3 slots, so the steps run at ~4/5/6
 * live players, past this VM's 4.1 peak-2 note.  The declared cap (8 — the registry size,
 * playback.h) is tested as the mechanism it is: fill from wherever we stand, the fill stops
 * with a clean 0 (a predictable refusal), and destroy hands slots back.  The measured numbers
 * land in docs/integration.md, together with the device-pending clauses 4.1/4.2 assigned to
 * it.
 *
 * The spec's criterion for 无静默丢帧 is observability, so the loop counts its two outcomes
 * (playback.c's frames_drawn/frames_dropped, reported through statusH) — the test reads the
 * counters, never the screen.  The emulator asserts what IS observable at every step: every
 * instance's clock advances and its drawn counter advances (playback continues — and nothing
 * crashed, since this test process is alive to read the counters); the pace and drop VALUES
 * are records (past 2 the GPU passthrough drowns — 4.1's records; the numbers go to the doc).
 */
import { describe, it, expect } from '@ohos/hypium';
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import native from 'libcyplayer_native.so';
import { PlayerCore } from '../../../../Index';
import { recorder, SurfaceRef } from '../shared/InjectionRecorder';

function settle(ms: number): Promise<void> {
  return new Promise<void>((resolve) => setTimeout(() => resolve(), ms));
}

async function waitFor(cond: () => boolean, ms: number): Promise<boolean> {
  const t0 = Date.now();
  while (Date.now() - t0 < ms) {
    if (cond())
      return true;
    await settle(500);
  }
  return false;
}

/* The tests' staging route (the bare app context's filesDir is empty — the Subtitles test's
 * measured trap). */
async function stage(name: string): Promise<string> {
  const d = abilityDelegatorRegistry.getAbilityDelegator();
  const ctx = d.getAppContext().getApplicationContext().createModuleContext('cyplayer_test');
  const data = ctx.resourceManager.getRawFileContentSync(name);
  const path = ctx.filesDir + '/' + name;
  const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
  fs.writeSync(file.fd, data.buffer as ArrayBuffer);
  fs.closeSync(file.fd);
  return path;
}

/* statusH's three numbers the ladder reads — kept as a plain tuple so the .d.ts interface
 * type never has to be imported across the bridge (the ArkTS strict-mode landing). */
function readCounters(handle: number): number[] {
  const s = native.statusH(handle);
  return [s.position_us, s.frames_drawn, s.frames_dropped];
}

export default function concurrencyTest() {
  describe('Concurrency', () => {
    it('ladder_1_to_3_playback_continues_at_every_step', 0, async () => {
      expect(await waitFor(() => recorder.testSurfaces.a.id !== '' &&
        recorder.testSurfaces.b.id !== '' && recorder.testSurfaces.rebind.id !== '',
        20000)).assertTrue();
      const path = await stage('listfixture.mkv');
      const surfs: SurfaceRef[] =
        [recorder.testSurfaces.a, recorder.testSurfaces.b, recorder.testSurfaces.rebind];
      for (let n = 1; n <= 3; n++) {
        const cores: PlayerCore[] = [];
        for (let i = 0; i < n; i++) {
          const c = new PlayerCore();
          cores.push(c);
          c.bind(surfs[i].id, surfs[i].w, surfs[i].h);
          c.prepareOn(path, 0);
          c.playOn();
        }
        await settle(2000);
        const t0 = Date.now();
        const s0: number[][] = cores.map((c: PlayerCore): number[] => readCounters(c.handle));
        await settle(5000);
        const wall = Date.now() - t0;
        const s1: number[][] = cores.map((c: PlayerCore): number[] => readCounters(c.handle));
        for (let i = 0; i < n; i++) {
          const adv = s1[i][0] - s0[i][0];
          const drew = s1[i][1] - s0[i][1];
          const drop = s1[i][2] - s0[i][2];
          /* The doc's numbers: pace and drops per instance per step.  %{public}d throughout —
           * this system's hilog prints %{public}lld literally (measured 2026-10-31: the
           * placeholder comes out as '}lld' and the numbers are lost); the values fit. */
          hilog.info(0xC123, 'cyplayer',
            '4.4 ladder n=%{public}d inst%{public}d: advanced %{public}d us in %{public}d ms wall, drew %{public}d, dropped %{public}d',
            n, i, adv, wall, drew, drop);
          /* The spec's THEN, observable on the emulator: playback continues (the clock moves,
           * frames reach the screen) and nothing crashed — the process is alive to read the
           * counters.  The pace VALUE is the record, not the assertion (4.1's records). */
          expect(adv > 0 ? '' : `n=${n} inst${i}: the clock did not advance (${adv} us)`).assertEqual('');
          expect(drew > 0 ? '' : `n=${n} inst${i}: the drawn counter did not advance`).assertEqual('');
        }
        for (const c of cores) {
          c.stopOn();
          c.destroy();
        }
        await settle(1000);
      }
    })

    it('declared_cap_refuses_cleanly_and_slots_come_back', 0, async () => {
      /* The declared cap is the registry size (playback.h PLAYBACK_MAX_INSTANCES = 8) — the
       * number the integration doc declares for real devices.  The test page's list stage is
       * an ACTIVE integrator (the 4.1 stage — its policy plays on bind), so the registry is
       * NOT empty when this test starts and the test cannot claim handles 1..8 (measured
       * 2026-10-31: the page holds slots).  What IS testable: fill from wherever we stand —
       * the fill STOPS (a full registry answers 0: a predictable refusal, and the spec's
       * degradation bar is 可预期 — a clean no is predictable), no crash, and destroy hands a
       * slot back.  The creates are calloc'd structs only — no media, no threads — so this
       * tests the registry mechanism, not the LMK zone (4.1). */
      const mine: number[] = [];
      let h = native.createInstance();
      while (h !== 0) {
        mine.push(h);
        h = native.createInstance();
      }
      expect(mine.length > 0 ? '' : 'the registry should not already be full').assertEqual('');
      expect(native.createInstance() === 0 ? '' : 'a full registry must keep refusing with 0').assertEqual('');
      const freed = mine[mine.length - 1];
      native.destroyInstance(freed);
      expect(native.createInstance() === freed ? '' : `destroyed slot ${freed} should be handed out again`).assertEqual('');
      mine.push(freed);   /* the re-taken slot is mine too — same cleanup path */
      for (const g of mine)
        native.destroyInstance(g);
      /* The loop TERMINATED — that is the cap being enforced (an unbounded registry would
       * spin here); the declared number (8, playback.h) is the doc's to state. */
    })
  })
}
