/*
 * Task 5.1 — the unified control surface on the device (spec 统一控制动词, the 控制动词形状
 * 一致 scenario): ONE drive function, typed PlayerKernel, runs BOTH kernels through the same
 * call list on the same local source — the test proves the shape by having literally one code
 * path (the scenario's THEN: 形状一致, 无需分叉适配代码).  The source is golden-h264.mp4
 * (H.264+AAC — the codecs the system framework reaches; the FFmpeg kernel plays anything, the
 * system kernel needs the system's list — the subset the spec names).
 *
 * Timing honesty: PlayerCore's transitions land synchronously at the verb (D9's machine);
 * AVPlayerCore's land the same way (its adapter enforces the same table) while the system
 * catches up through its own callbacks.  The test settles after each step so both sequences
 * are observed complete; the SEQUENCE is the shape.
 *
 * Kernel B here is the test process's own PlayerCore on the legacy default path (the 2.7/2.8
 * shape — the test is the first to prepare, so it owns native); its bind lands on a registry
 * handle like every list-scene instance does.  Kernel A is AVPlayerCore on the other test
 * surface.  The page's resident players (the 4.1 stage) keep running underneath — the
 * registry and the legacy path coexist (4.1/4.2's green proves it).
 */
import { describe, it, expect } from '@ohos/hypium';
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { PlayerCore, PlayerKernel, AVPlayerCore, PlayerState, stateName } from '../../../../Index';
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

/* THE one code path — typed to the interface, no kernel branches.  Returns
 * [observed states, observed events, observed settings keys]. */
async function drive(k: PlayerKernel, s: SurfaceRef, path: string): Promise<string[][]> {
  const states: string[] = [];
  const events: string[] = [];
  const settings: string[] = [];
  k.onStateChange((st: PlayerState) => { states.push(stateName(st)); });
  k.onEvent((type: string, code: number, message: string,
             startUs: number, endUs: number) => { events.push(type); });
  k.onSettingsChange((key: string, value: number | boolean | string) => { settings.push(key); });
  k.bind(s.id, s.w, s.h);
  expect(k.prepare(path, 0)).assertTrue();
  await settle(1500);
  expect(k.play()).assertTrue();
  await settle(1500);
  k.seek(2000000);
  await settle(1000);
  k.setVolume(0.5);
  k.setSpeed(1.5);
  k.setSetting('speed', 1.25);   /* the shared settings API — the shape the panel uses */
  await settle(500);
  expect(k.pause()).assertTrue();
  await settle(1000);
  expect(k.resume()).assertTrue();
  await settle(1000);
  expect(k.stop()).assertTrue();
  await settle(1000);
  expect(k.reset()).assertTrue();
  k.unbind();
  k.destroy();
  return [states, events, settings];
}

export default function kernelATest() {
  describe('KernelA', () => {
    it('one_code_path_both_kernels_same_shape', 0, async () => {
      expect(await waitFor(() => recorder.testSurfaces.a.id !== '' &&
        recorder.testSurfaces.b.id !== '', 20000)).assertTrue();
      const path = await stage('golden-h264.mp4');
      const kb: PlayerKernel = new PlayerCore();      /* kernel B — the FFmpeg core */
      const ka: PlayerKernel = new AVPlayerCore();    /* kernel A — the system player */
      const b = await drive(kb, recorder.testSurfaces.a, path);
      const a = await drive(ka, recorder.testSurfaces.b, path);
      /* The machine's table (D9) pins the sequence — both kernels, the same edges: */
      expect(b[0].join(',')).assertEqual('prepared,playing,paused,playing,stopped,idle');
      expect(a[0].join(',')).assertEqual(b[0].join(','));
      /* The settings API shape: the one setSetting fires the callback on both kernels. */
      expect(b[2].join(',')).assertEqual('speed');
      expect(a[2].join(',')).assertEqual(b[2].join(','));
      /* Events: the SHAPE is the shared 5-param callback (the drive's one cb — the scenario's
       * proof); the CONTENT is kernel behavior, and D13 says capability is not equal.  On
       * this emulator kernel B's loop reports buffering edges (3.5's measured micro-underflow
       * ring) while the system player buffers silently.  Record, don't equate. */
      hilog.info(0xC123, 'cyplayer',
        '5.1 shape record — kernel B events: %{public}s | kernel A events: %{public}s',
        b[1].join(','), a[1].join(','));
    })

    it('kernel_a_settings_api_shape_holds_alone', 0, async () => {
      /* The shared per-instance settings API (D8) on kernel A alone: setSetting stores,
       * notifies, and setting() answers the override — the same shape PlayerCore's has (the
       * spec's 共享 UI 与设置; the panel wiring lands with 5.2).  At Idle the applies list is
       * gated on a live mechanism (both kernels), so this pins the API, not the snap. */
      const k = new AVPlayerCore();
      const seen: string[] = [];
      k.onSettingsChange((key: string, value: number | boolean | string) => { seen.push(key); });
      k.setSetting('speed', 1.3);          /* not a system step — the snap is the header's list */
      k.setSetting('bufferMaxS', 5);       /* stored, not applied — the header's honest list */
      expect(k.setting('speed')).assertEqual(1.3);
      expect(k.setting('bufferMaxS')).assertEqual(5);
      expect(seen.join(',')).assertEqual('speed,bufferMaxS');
    })
  })
}
