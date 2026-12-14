/*
 * Task 2.6's spike test — the question is in audiospike.h's header comment: can THIS device
 * produce sound at all?  The 2.4 probe proved the emulator rasterizes for real; audio is a
 * different subsystem and gets its own answer.
 *
 * What the answer decides: if the ladder walks to callbacks and a moving GetTimestamp, the
 * audio layer can be built and verified HERE — the renderer exists, the framework pulls data,
 * and the hardware clock the sync measurement rests on advances.  If generate fails, the guest
 * has no output path and 2.6's verification waits for a real device.
 *
 * The facts, pinned as measured 2026-10-23: every ladder step AUDIOSTREAM_SUCCESS, generate ok,
 * 127 callbacks in the 2 s window, frame_position advanced to 115872 (~2.4 s at 48 kHz — the
 * window plus pipeline latency), underflow 0.  One rule came out of the run and it is
 * load-bearing: the framework asked for ~15.7 ms chunks, NOT the 20 ms the builder was told —
 * size every callback from the size it is given, never from the configured frame size.
 *
 * No staging, no context: audioSpike takes no arguments and reads no files.  Same rule as the
 * hwProbe/renderProbe tests — the fewer things between the question and the answer.
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { describe, it, expect } from '@ohos/hypium';
import { audioSpike, AudioSpikeResult } from '../../../../Internal';

export default function audioSpikeTest() {
  describe('AudioSpike', () => {
    it('the_renderer_ladder_walks_on_this_device', 0, () => {
      const r: AudioSpikeResult = audioSpike();
      hilog.info(0xC123, 'cyplayer',
        'audiospike test: builder=%{public}d gen=%{public}d start=%{public}d seen=%{public}d ' +
        'ts=%{public}d pos=%{public}d under=%{public}d note=%{public}s',
        r.builder_create, r.generate_renderer, r.start, r.callbacks_seen,
        r.get_timestamp, r.frame_position, r.underflow_count, r.note);
      /* The assertions are the measured facts, not hopes: the emulator answered YES to every
       * step.  callbacks_seen > 0 is the answer that matters — the framework called back for
       * data, which means an output path exists and is running. */
      expect(r.builder_create).assertEqual(0);
      expect(r.generate_renderer).assertEqual(0);
      expect(r.start).assertEqual(0);
      expect(r.callbacks_seen > 0).assertTrue();
      expect(r.get_timestamp).assertEqual(0);
      expect(r.frame_position > 0).assertTrue();
      expect(r.underflow_count).assertEqual(0);
      expect(r.stop).assertEqual(0);
      expect(r.release).assertEqual(0);
    })
  })
}
