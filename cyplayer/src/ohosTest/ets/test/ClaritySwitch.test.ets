/*
 * Task 3.3's clarity-switch test — the ui-layer spec's 面板选择清晰度 scenario's THEN half:
 * 流切换后播放位置连续，无重新起播黑屏间隙（网络允许时）.  The panel's half (the selection
 * fires the host's callback immediately) is MenuPanel.test.ets; THIS file owns the switch's
 * contract: the position is the thing that must survive the switch.
 *
 * The mechanism is the ArkTS orchestration over the existing verbs — the host's callback fires,
 * the business layer re-opens the other variant at the carried position (stop → prepare →
 * seek → play; the state machine's legal edges, D9).  No new native verb: the spec's
 * "网络允许时" caveat is the network's, not the mechanism's — on a local fixture the gap
 * exists and the position continuity is what is checkable.  The same golden.mp4 stands in for
 * "the other variant" — the mechanism, not the ladder, is the thing under test.
 *
 * This file owns native (single instance until 4.1), so it runs in the native group, before
 * Settings (which gets to be last).
 */
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { describe, beforeAll, it, expect } from '@ohos/hypium';
import { PlayerCore, seekTo, playbackStatus, PlaybackStatus } from '../../../../Index';

let ctx: common.Context;
let sandbox: string;
let fixturePath: string;

function settle(ms: number): Promise<void> {
  return new Promise<void>((resolve) => setTimeout(() => resolve(), ms));
}

function stage(name: string): string {
  const data: Uint8Array = ctx.resourceManager.getRawFileContentSync(name);
  const path: string = sandbox + '/' + name;
  const file: fs.File = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
  fs.writeSync(file.fd, data.buffer as ArrayBuffer);
  fs.closeSync(file.fd);
  return path;
}

export default function claritySwitchTest() {
  describe('ClaritySwitch', () => {
    beforeAll(() => {
      const delegator = abilityDelegatorRegistry.getAbilityDelegator();
      const args = abilityDelegatorRegistry.getArguments();
      ctx = delegator.getAppContext().getApplicationContext()
        .createModuleContext(args.parameters['-m']);
      sandbox = ctx.filesDir + '/golden';   /* the same staging dir GoldenDemux made */
      if (!fs.accessSync(sandbox)) {
        fs.mkdirSync(sandbox);
      }
      fixturePath = stage('golden.mp4');
      hilog.info(0xC123, 'cyplayer', 'staged %{public}s for the clarity switch', fixturePath);
    })

    it('the_switch_keeps_the_position_continuous', 0, async () => {
      const p = new PlayerCore();
      expect(p.prepare(fixturePath, 0)).assertTrue();
      expect(p.play()).assertTrue();
      await settle(2000);                   /* let it run so there is a position to carry */
      const p1: PlaybackStatus = playbackStatus();
      expect(p1.position_us > 0).assertTrue();
      /* The switch the panel drives, end to end: stop → prepare (the other variant) → seek to
       * the carried position → play.  The seek lands on the keyframe at/before the target and
       * the decoder drops to the point (playback.h) — the position is the thing that survives. */
      expect(p.stop()).assertTrue();
      p.reset();                              /* Stopped -> Idle — prepare needs Idle (the
                                               * transition table, PlayerCore.ets's header) */
      expect(p.prepare(fixturePath, 0)).assertTrue();
      seekTo(p1.position_us);
      expect(p.play()).assertTrue();
      await settle(1000);
      const p2: PlaybackStatus = playbackStatus();
      /* Within 1.5 s of where it was (the settle itself advances the clock ~1 s), and nowhere
       * near 0 — a reset would land at the top, and the spec says it SHALL NOT. */
      const drift = Math.abs(p2.position_us - p1.position_us);
      expect(drift < 1500000).assertTrue();
      expect(p2.position_us > 1000000).assertTrue();
      expect(p.stop()).assertTrue();
    })
  })
}
