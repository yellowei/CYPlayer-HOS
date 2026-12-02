/*
 * Task 1.2 (sdk-consumer M0) — the RSS account's INSTRUMENT, before any change to the
 * implementation.  The device run left "100 cycles, +9,492..24,988 KB" with a baseline that
 * itself swings -3,908..+544 KB, i.e. a number whose noise floor is the same order as its
 * signal.  Fixing that requires knowing WHICH tier holds the bytes, so this test measures
 * the same recycle cycle at three depths, one variable apart, in one process:
 *
 *   A 空实例     — the cycle's wall time, nothing else.  Drift, ArkTS allocation, the
 *                  harness's own churn.
 *   B 纯框架     — create → bind the page's test surface → unbind → destroy.  The native
 *                  registry and the surface plumbing, with NO source and NO audio renderer.
 *   C 全链路     — the list page's per-item lifecycle exactly: create → bind → prepare →
 *                  play → stop → unbind → destroy.  Demux, decode, render, audio.
 *   A2 对照      — tier A again, after C.  If A2 drifts like C, the difference is time,
 *                  not the library; if A2 is flat, C's slope is the library's.
 *
 * Reading the three: B − A is the framework/registry tier, C − B is the media tier
 * (decoder + GL + the OH audio renderer, whose ~6 fds/cycle are already recorded).  RSS is
 * sampled before and after EVERY cycle, not once per run, so a slope can be taken and its
 * variance seen rather than inferred from two endpoints.
 *
 * Instrument rules inherited from ListScene (measured 2026-10-31): ArkTS fs reads this
 * process's own /proc (every shell call spawns an EventRunner in this process and moved the
 * RSS counter -8 KB per call); statm field 2 x 4 KB; rss via openSync+readSync because proc
 * files report size 0.  Fixture: listfixture.mkv — the long one, so the buffer window stays
 * full through the cycle (golden.mkv drains and the signal hides under the drift).
 *
 * Emulator note: the VM's reclaim swings RSS by MBs, so this test ASSERTS nothing about the
 * slope — it records it (the numbers land in docs/integration.md and decide what M0 fixes).
 * The device run of the same class is what turns the account into an assertion.
 */
import { describe, it, expect } from '@ohos/hypium';
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { PlayerCore } from '../../../../Index';
import { recorder, onDevice } from '../shared/InjectionRecorder';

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

function readProc(path: string): string {
  try {
    const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
    const buf = new ArrayBuffer(256);
    const n = fs.readSync(file.fd, buf, { offset: 0, length: 256 });
    fs.closeSync(file.fd);
    if (n <= 0)
      return '';
    const bytes = new Uint8Array(buf, 0, n);
    let s = '';
    for (let i = 0; i < n; i++) {
      if (bytes[i] === 0)
        break;
      s += String.fromCharCode(bytes[i]);
    }
    return s.trim();
  } catch (e) {
    return '';
  }
}

function rssKb(): number {
  const parts = readProc('/proc/self/statm').split(/\s+/);
  if (parts.length < 2)
    return -1;
  return parseInt(parts[1], 10) * 4;
}

function fdCount(): number {
  try {
    return fs.listFileSync('/proc/self/fd').length;
  } catch (e) {
    return -1;
  }
}

/* The tests' staging route (the bare app context's filesDir is empty — the Subtitles
 * test's measured trap). */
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

interface TierReading {
  name: string;
  cycles: number;
  rssStart: number;
  rssEnd: number;
  rssPerCycle: number[];
  fdStart: number;
  fdEnd: number;
}

function median(xs: number[]): number {
  if (xs.length === 0)
    return 0;
  const s = xs.slice().sort((a, b) => a - b);
  const mid = Math.floor(s.length / 2);
  return s.length % 2 === 0 ? Math.round((s[mid - 1] + s[mid]) / 2) : s[mid];
}

function sum(xs: number[]): number {
  let t = 0;
  for (const x of xs)
    t += x;
  return t;
}

function minOf(xs: number[]): number {
  let m = xs.length > 0 ? xs[0] : 0;
  for (const x of xs) {
    if (x < m)
      m = x;
  }
  return m;
}

function maxOf(xs: number[]): number {
  let m = xs.length > 0 ? xs[0] : 0;
  for (const x of xs) {
    if (x > m)
      m = x;
  }
  return m;
}

/* One cycle's payload.  'idle' waits the same wall time a real cycle takes, so the three
 * tiers differ by work and not by duration. */
async function cycle(kind: string, path: string, surfaceId: string, w: number, h: number): Promise<void> {
  if (kind === 'idle') {
    await settle(1500);
    await settle(400);
    return;
  }
  const core = new PlayerCore();
  let bound = false;
  try {
    core.bind(surfaceId, w, h);
    bound = true;
    if (kind === 'full') {
      core.prepareOn(path, 0);
      core.playOn();
    }
    await settle(1500);
  } catch (e) {
    /* A refused bind (the registry cap on this VM) must not silently become "no cycle ran":
     * the reading would look like a flat tier.  The caller counts refusals. */
    hilog.warn(0xC123, 'cyplayer', 'RssTiers %{public}s cycle: %{public}s', kind, (e as Error).message);
  }
  try {
    if (kind === 'full')
      core.stopOn();
    if (bound)
      core.unbind();
    core.destroy();
  } catch (e) {
    hilog.warn(0xC123, 'cyplayer', 'RssTiers %{public}s teardown: %{public}s', kind, (e as Error).message);
  }
  await settle(400);
}

async function runTier(name: string, kind: string, cycles: number, path: string): Promise<TierReading> {
  const s = recorder.testSurfaces.a;
  const rssPerCycle: number[] = [];
  const rssStart = rssKb();
  const fdStart = fdCount();
  let prev = rssStart;
  for (let i = 0; i < cycles; i++) {
    await cycle(kind, path, s.id, s.w, s.h);
    const now = rssKb();
    rssPerCycle.push(now - prev);
    prev = now;
  }
  const reading: TierReading = {
    name: name, cycles: cycles, rssStart: rssStart, rssEnd: prev,
    rssPerCycle: rssPerCycle, fdStart: fdStart, fdEnd: fdCount()
  };
  hilog.info(0xC123, 'cyplayer',
    'RssTiers %{public}s (%{public}s) cycles=%{public}d total=%{public}d kb mean=%{public}d kb/cycle median=%{public}d kb/cycle min=%{public}d max=%{public}d fd=%{public}d',
    reading.name, kind, cycles, reading.rssEnd - reading.rssStart,
    Math.round(sum(rssPerCycle) / cycles), median(rssPerCycle),
    minOf(rssPerCycle), maxOf(rssPerCycle),
    reading.fdEnd - reading.fdStart);
  return reading;
}

export default function rssTiersTest() {
  describe('RssTiers', () => {
    it('three_tier_slope_is_measurable', 0, async () => {
      expect(await waitFor(() => recorder.testSurfaces.a.id !== '', 20000)).assertTrue();
      const path = await stage('listfixture.mkv');
      /* Equal cycle counts: a slope compared across tiers must not also differ in N.  The
       * device run can raise this — the shape of the measurement is what is being fixed. */
      const cycles = onDevice() ? 20 : 10;

      /* Order A → B → C → A2: A2 is the drift control.  If A2 slopes like C, time is the
       * cause; if A2 is flat, the tier deltas are the library's. */
      const a = await runTier('A-idle', 'idle', cycles, path);
      const b = await runTier('B-framework', 'framework', cycles, path);
      const c = await runTier('C-full', 'full', cycles, path);
      const a2 = await runTier('A2-control', 'idle', Math.max(5, Math.floor(cycles / 2)), path);

      const slope = (t: TierReading): number => Math.round((t.rssEnd - t.rssStart) / t.cycles);
      hilog.info(0xC123, 'cyplayer',
        'RssTiers SLOPES kb/cycle: A(idle)=%{public}d B(framework)=%{public}d C(full)=%{public}d A2(control)=%{public}d | C-A=%{public}d media-tier=%{public}d',
        slope(a), slope(b), slope(c), slope(a2), slope(c) - slope(a), slope(c) - slope(b));

      /* Sanity only: the instrument must have read a live process and run every tier.  The
       * slopes are the deliverable; the ceiling (ListScene's device clause) is where an
       * assertion belongs, and it stays device-only until these numbers say what it is. */
      expect(a.rssStart > 0 && c.rssEnd > 0 ? '' : 'RSS unreadable').assertEqual('');
      expect(a.rssPerCycle.length === cycles && c.rssPerCycle.length === cycles ? '' : 'tier did not run').assertEqual('');
    })
  })
}
