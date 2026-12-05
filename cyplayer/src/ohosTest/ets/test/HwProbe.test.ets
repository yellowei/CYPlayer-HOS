/*
 * Task 2.3's spike test — the question is in hwprobe.h's header comment: can THIS device's
 * media framework bring up an OH_AVCodec video decoder?  The test runs the ladder for AVC and
 * HEVC and logs every step; the log is the deliverable, and the assertion is only that the
 * probe ran at all (a hang or a crash here is also an answer, just a louder one).
 *
 * What the answer decides: if the ladder passes on the emulator, the hardware path is testable
 * here and the golden comparison runs on it; if it fails, the emulator can only test the
 * fallback, and the hardware path's golden comparison waits for a real device.  The backend
 * gets built either way — this test just says which half of it the emulator can see.
 *
 * No staging, no context: hwProbe takes no arguments and reads no files.  It is the smallest
 * test in the suite on purpose — the fewer things between the question and the answer.
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { describe, it, expect } from '@ohos/hypium';
import { hwProbe, HwProbeResult, HwProbeCodec } from '../../../../Internal';

export default function hwProbeTest() {
  describe('HwProbe', () => {
    it('the_ladder_runs_on_this_device', 0, () => {
      const r: HwProbeResult = hwProbe();
      const codecs: HwProbeCodec[] = [r.avc, r.hevc];
      for (const c of codecs) {
        hilog.info(0xC123, 'cyplayer', 'hwprobe %{public}s: failed_at=%{public}d',
          c.mime, c.failed_at);
        for (const s of c.steps) {
          hilog.info(0xC123, 'cyplayer', 'hwprobe   %{public}s.%{public}s = %{public}d',
            c.mime, s.step, s.result);
        }
      }
      /* The probe ran — that is the assertion; the ladder's outcome is the log above.  Both
       * codecs answered with the full ladder, so neither call was cut short. */
      expect(r.avc.steps.length).assertEqual(5);
      expect(r.hevc.steps.length).assertEqual(5);
    })
  })
}
