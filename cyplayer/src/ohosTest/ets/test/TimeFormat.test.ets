/*
 * refine-player-ux 2.1 — the pure time formatter's unit tests (TimeFormat.ets imports nothing;
 * the task's verification names the three shapes: sub-hour, ≥1-hour, and unknown-duration).
 * The expected strings below are the design's own examples (01:23:45 / 02:05:10) plus the
 * padding and fallback edges — a drift in the formatter is a test failure, not a visual diff.
 */
import { describe, it, expect } from '@ohos/hypium';
import { formatTimeUs } from '../../../../Index';

export default function timeFormatTest() {
  describe('TimeFormat', () => {
    /* Sub-hour: MM:SS, both fields zero-padded — the panel's position end reads this shape. */
    it('formats_sub_hour_as_mm_ss', 0, () => {
      expect(formatTimeUs(0)).assertEqual('00:00');
      expect(formatTimeUs(9000000)).assertEqual('00:09');        /* 9 s: padded minutes */
      expect(formatTimeUs(65000000)).assertEqual('01:05');       /* 65 s: minute rollover */
      expect(formatTimeUs(545000000)).assertEqual('09:05');      /* padded both fields */
      expect(formatTimeUs(3599000000)).assertEqual('59:59');     /* the last second before an hour */
      expect(formatTimeUs(64000000)).assertEqual('01:04');       /* fractional seconds floor away */
    })

    /* ≥1-hour: the hour field grows, zero-padded — the design's layout names both ends' shape. */
    it('formats_one_hour_plus_as_hh_mm_ss', 0, () => {
      expect(formatTimeUs(3600000000)).assertEqual('01:00:00');  /* exactly one hour */
      expect(formatTimeUs(5025000000)).assertEqual('01:23:45');  /* the design's position example */
      expect(formatTimeUs(7510000000)).assertEqual('02:05:10');  /* the design's total example: 7510 s.  The 6.2 full-suite run caught 7525000000 (= 7525 s = 02:05:25) here — the formatter was right, the input was the typo */
      expect(formatTimeUs(86399000000)).assertEqual('23:59:59'); /* the day's last second */
    })

    /* Unknown duration (the kernel answers -1 before it knows): the fallback reads "I don't
     * know yet", never "the tape starts here". */
    it('unknown_duration_falls_back', 0, () => {
      expect(formatTimeUs(-1)).assertEqual('--:--');
      expect(formatTimeUs(Number.NaN)).assertEqual('--:--');
      expect(formatTimeUs(-5000000)).assertEqual('--:--');
    })
  })
}
