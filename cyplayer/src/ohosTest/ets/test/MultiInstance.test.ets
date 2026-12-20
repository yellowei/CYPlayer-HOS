/*
 * Task 4.2 — the multi-instance scenarios on the device (the pure-model half lives in
 * Visibility.test.ets).  The test is the integrator: its own PlayerCores bind the page's three
 * tiny test surfaces (reported through the recorder — the page is just the surface provider),
 * stage their own fixture copy, and drive the per-instance verbs (the .so's _h entry points —
 * PlayerCore routes its own settings calls by handle).
 *
 * The emulator's measured concurrency capacity is ~1-2 instances (4.1's records: the GPU
 * passthrough drowns past that) — the dual-instance test runs at exactly 2, the rest at 1.
 * Speed is Sonic-bypassed on the emulator (the 3.3 decision), so the speed-isolation scenario
 * asserts what IS observable here (no cross-talk, both keep running) and records the pace
 * effect for the real device.
 */
import { describe, it, expect } from '@ohos/hypium';
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import native from 'libcyffmpeg.so';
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

export default function multiInstanceTest() {
  describe('MultiInstance', () => {
    it('dual_instance_pause_is_independent', 0, async () => {
      expect(await waitFor(() => recorder.testSurfaces.a.id !== '' && recorder.testSurfaces.b.id !== '',
        20000)).assertTrue();
      const path = await stage('listfixture.mkv');
      const a = new PlayerCore();
      const b = new PlayerCore();
      const sa = recorder.testSurfaces.a, sb = recorder.testSurfaces.b;
      a.bind(sa.id, sa.w, sa.h); b.bind(sb.id, sb.w, sb.h);
      a.prepare(path, 0); b.prepare(path, 0);
      a.play(); b.play();
      await settle(3000);
      const a0 = native.statusH(a.handle).position_us;
      const b0 = native.statusH(b.handle).position_us;
      a.pause();
      await settle(3000);
      const a1 = native.statusH(a.handle).position_us;
      const b1 = native.statusH(b.handle).position_us;
      /* The spec's scenario: one paused, the other unaffected, callbacks independent. */
      expect(a1 - a0 < 500000 ? '' : `paused instance advanced ${a1 - a0} us`).assertEqual('');
      expect(b1 - b0 > 1500000 ? '' : `the other instance only advanced ${b1 - b0} us`).assertEqual('');
      a.stop(); a.destroy(); b.stop(); b.destroy();
    })

    it('speed_setting_isolated_per_instance', 0, async () => {
      const path = await stage('listfixture.mkv');
      const a = new PlayerCore();
      const b = new PlayerCore();
      const sa = recorder.testSurfaces.a, sb = recorder.testSurfaces.b;
      a.bind(sa.id, sa.w, sa.h); b.bind(sb.id, sb.w, sb.h);
      a.prepare(path, 0); b.prepare(path, 0);
      a.play(); b.play();
      await settle(2000);
      a.setSetting('speed', 2.0);      /* PlayerCore routes by handle — the registry verb */
      await settle(4000);
      const b0 = native.statusH(b.handle).position_us;
      await settle(3000);
      const b1 = native.statusH(b.handle).position_us;
      /* Sonic is bypassed on this emulator (the 3.3 decision) — the pace EFFECT is device-
       * pending; what IS observable here: A's change must not disturb B (no cross-talk — the
       * settings are per-instance structs in the registry). */
      expect(b1 - b0 > 1500000 ? '' : `B only advanced ${b1 - b0} us after A's speed change`).assertEqual('');
      a.stop(); a.destroy(); b.stop(); b.destroy();
    })

    it('rendermode_isolated_per_instance', 0, async () => {
      /* Task 4.4 (D-ux7): mode was reachable only through the owner's legacy verb — a second
       * instance's renderMode change did nothing.  Now the registry instance has its own verb:
       * the change moves THAT instance's mode and leaves the owner's alone.  The owner is the
       * handle-0 nativeOwner (prepare claims it, stop releases it); the second binds its own
       * surface — its own renderer — and plays, so the verb lands on a live renderer too. */
      const path = await stage('listfixture.mkv');
      const owner = new PlayerCore();
      const second = new PlayerCore();
      const sb = recorder.testSurfaces.b;
      expect(await waitFor(() => sb.id !== '', 20000)).assertTrue();
      owner.prepare(path, 0);            /* claims nativeOwner — g_pb exists, mode 0 (LETTERBOX) */
      second.bind(sb.id, sb.w, sb.h);    /* handle 1+ — its own renderer (the registry's) */
      second.prepare(path, 0);
      second.play();                     /* live path: the loop draws through the instance's renderer */
      await settle(1000);
      expect(native.modeH(0)).assertEqual(0);          /* the owner starts at LETTERBOX */
      second.setSetting('renderMode', 2);              /* STRETCH — scoped to its own handle */
      await settle(500);
      expect(native.modeH(second.handle)).assertEqual(2);  /* that instance's mode MOVED */
      expect(native.modeH(0)).assertEqual(0);               /* the owner's did not */
      second.stop();
      second.destroy();
      owner.stop();                   /* the handle-0 stop releases nativeOwner — no pollution */
    })

    it('survival_boundary_position_survives_unbind', 0, async () => {
      const path = await stage('golden-audio2.mkv');   /* two audio tracks — the track case */
      const p = new PlayerCore();
      const s = recorder.testSurfaces.a;
      p.bind(s.id, s.w, s.h);
      p.prepare(path, 0);
      p.play();
      await settle(6000);
      p.setSetting('speed', 1.5);                        /* the per-instance settings */
      native.setVolumeH(p.handle, 0.5);
      native.selectAudioTrackH(p.handle, 1);             /* the second track (the request pattern) */
      await settle(2000);
      const before = native.statusH(p.handle).position_us;
      p.stop();          /* the page's policy: stop, then unbind (the machine's own edges) */
      p.unbind();
      await settle(1000);
      const s2 = recorder.testSurfaces.rebind;
      p.bind(s2.id, s2.w, s2.h);
      p.prepare(path, 0);
      /* The spec's wording: the position IS the pre-recycle value — the SURVIVED field, read
       * before play (the buffers genuinely don't survive, but task 1.3 makes the rebuilt
       * mechanism RESUME there — the decode clock is reconstructed at the survived position,
       * so this case's play-on reads ≥ this value, never 0).  The settings are per-instance
       * struct fields — the code is the proof; the pace is Sonic-bypassed on the emulator. */
      const survived = native.statusH(p.handle).position_us;
      expect(survived > before - 2000000 ? '' : `survived field ${survived}, was ${before}`).assertEqual('');
      p.play();
      await settle(3000);
      expect(native.statusH(p.handle).position_us > 1000000 ? '' : 'the re-bound mechanism plays on').assertEqual('');
      p.stop(); p.destroy();
    })

    it('recycle_resumes_at_the_survived_position', 0, async () => {
      /* Task 1.3's directed case: the device account (2026-11-07, D20) read 0 µs after a
       * recycle and did not continue.  The clock must be REBUILT at the survived position —
       * a fresh mechanism that silently starts from zero fails here on both hosts. */
      const path = await stage('golden.mp4');   /* 8 s, audio+video — the resume plans a seek */
      const p = new PlayerCore();
      const s = recorder.testSurfaces.a;
      p.bind(s.id, s.w, s.h);
      p.prepare(path, 0);
      p.play();
      await settle(4000);
      const before = native.statusH(p.handle).position_us;
      p.stop();          /* the list's policy: stop, then unbind (the machine's own edges) */
      p.unbind();          /* the recycle boundary — the mechanism dies, the position survives */
      await settle(800);
      const s2 = recorder.testSurfaces.rebind;
      p.bind(s2.id, s2.w, s2.h);
      expect(p.reset()).assertTrue();          /* Stopped -> Idle: the machine's re-arm edge */
      expect(p.prepare(path, 0)).assertTrue();   /* asserted — a reject here would make the
                                                    * play below vacuous (the survival case's
                                                    * own lesson: its position read was the field) */
      const survived = native.statusH(p.handle).position_us;
      expect(survived > before - 1000000 ? '' : `survived field ${survived}, was ${before}`).assertEqual('');
      expect(p.play()).assertTrue();
      await settle(700);   /* the seek lands on its keyframe (≤0.5 s step in this fixture) */
      const resumed = native.statusH(p.handle).position_us;
      /* The directed half, asserted on BOTH hosts: the rebuilt clock starts AT the survived
       * position (1.5 s of keyframe slack), not at 0. */
      expect(resumed > survived - 1500000
        ? '' : `the rebuilt clock resumed at ${resumed} us, survived ${survived} — the 0 µs account`).assertEqual('');
      await settle(2000);
      const later = native.statusH(p.handle).position_us;
      hilog.info(0xC123, 'cyplayer',
        'MultiInstance recycle-resume: before %{public}d, survived %{public}d, resumed %{public}d, later %{public}d (%{public}s)',
        before, survived, resumed, later, onDevice() ? 'asserted' : 'record — the VM clock floor');
      /* The advancing half: strict on the device; on the VM the audio clock's floor makes the
       * RATE meaningless, but a clock that does not move at all is still a failure. */
      if (onDevice())
        expect(later - resumed > 1000000
          ? '' : `the rebuilt clock only advanced ${later - resumed} us in 2000 ms`).assertEqual('');
      else
        expect(later > resumed ? '' : 'the rebuilt clock did not advance at all').assertEqual('');
      p.stop(); p.destroy();
    })

    it('race_unbind_during_playback_cancels_cleanly', 0, async () => {
      const path = await stage('listfixture.mkv');
      const p = new PlayerCore();
      const s = recorder.testSurfaces.a;
      p.bind(s.id, s.w, s.h);
      p.prepare(path, 0);
      p.play();
      p.unbind();          /* recycle mid-flight: D10 — unbind joins the loop and tears the
                              mechanism down; the state survives */
      await settle(1000);
      const s2 = recorder.testSurfaces.rebind;
      p.bind(s2.id, s2.w, s2.h);
      /* The emulator asserts the STRUCTURAL facts — the buffering task was cancelled not hung:
       * the legal re-arm edges all complete and the play verb lands.  The clock-dependent half
       * (the rebuilt mechanism playing on) is device-pending — the rebuilt audio path's clock
       * is this VM's known floor (4.1's framework-retention records). */
      expect(p.stop()).assertTrue();    /* the state survived as Playing — the edge is legal */
      expect(p.reset()).assertTrue();     /* Stopped -> Idle (the 2.7 re-arm edge) */
      expect(p.prepare(path, 0)).assertTrue();
      expect(p.play()).assertTrue();
      await settle(3000);
      /* Task 6.2: the clock half is asserted on the device (the emulator's audio clock is the
       * VM's floor — 4.1's framework-retention records); %d per the hilog %lld lesson (4.4). */
      const posU = native.statusH(p.handle).position_us;
      hilog.info(0xC123, 'cyplayer',
        'MultiInstance race-unbind: position after re-arm+play %{public}d us (%{public}s)',
        posU, onDevice() ? 'asserted' : 'record — the VM clock floor');
      if (onDevice())
        expect(posU > 0 ? '' : 'the rebuilt mechanism did not play on').assertEqual('');
      p.stop(); p.destroy();
    })

    it('race_seek_lands_in_the_instance_not_the_surface', 0, async () => {
      const path = await stage('listfixture.mkv');
      const p = new PlayerCore();
      const s = recorder.testSurfaces.a;
      p.bind(s.id, s.w, s.h);
      p.prepare(path, 0);
      p.play();
      native.seekH(p.handle, 10000000);   /* 10 s — the request pattern; the loop lands the
                                            * pending seek before it exits on unbind's stop */
      p.unbind();                          /* D10: the mechanism dies, the state survives */
      await settle(1000);
      const s2 = recorder.testSurfaces.rebind;
      p.bind(s2.id, s2.w, s2.h);
      /* The spec: the pending seek dies WITH the mechanism (the loop exits on stop before the
       * request lands) — the position stays at its pre-recycle value, unpolluted.  The emulator
       * asserts the structure (the survived field, the legal re-arm edges); the clock-dependent
       * half is device-pending (4.4's integration doc). */
      const survived = native.statusH(p.handle).position_us;
      expect(survived < 3000000 ? '' : `the discarded seek polluted the position: ${survived} us`).assertEqual('');
      expect(p.stop()).assertTrue();
      expect(p.reset()).assertTrue();
      expect(p.prepare(path, 0)).assertTrue();
      expect(p.play()).assertTrue();
      /* The spec: the seek result is not applied to the destroyed surface — the SURVIVED
       * position field carries it, and task 1.3 rebuilds the decode clock there on play.  The
       * discarded 10 s seek stayed below 3 s, so the resumed clock's first read is small. */
      await settle(3000);
      /* Task 6.2: the clock half asserted on the device (the structure half — the survived
       * field unpolluted by the discarded seek — is asserted on both). */
      const posU2 = native.statusH(p.handle).position_us;
      hilog.info(0xC123, 'cyplayer',
        'MultiInstance race-seek: position after re-arm+play %{public}d us (%{public}s)',
        posU2, onDevice() ? 'asserted' : 'record — the VM clock floor');
      if (onDevice())
        expect(posU2 > 0 ? '' : 'the rebuilt mechanism did not play on from the survived position').assertEqual('');
      p.stop(); p.destroy();
    })
  })
}
