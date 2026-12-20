/*
 * refine-player-ux 2.1 (D-ux3) — the pure human-readable time formatter: µs in, the
 * `01:23:45` shape out, for BOTH ends of the progress row (position / total duration) and the
 * seek preview bubble.  ArkUI-free like the rest of the pure layer (this file imports nothing),
 * so ohosTest drives it directly and the components just consume the string.
 *
 * The shape rule: sub-hour times read MM:SS (`09:05`), hour-plus times grow the hour field
 * (`01:23:45`) — the design's layout diagram names both shapes.  Unknown duration (the kernel
 * answers -1 before the duration is known) falls back to `--:--` rather than `00:00`: the
 * caller's honest "I don't know yet" must not read as "the tape starts here".
 *
 * The house unit is µs everywhere (seekTo, duration_us, position_us); the formatter converts
 * at the edge — nothing upstream learns the display shape.
 */

/* Zero-pad to two digits (String.padStart exists in ArkTS, but the house code keeps the pure
 * files dependency-free of platform shape — this is one line either way). */
function pad2(n: number): string {
  const s = String(n);
  return s.length >= 2 ? s : '0' + s;
}

/* µs → display text.  Negative (or NaN-guarded below) answers the unknown fallback; the rest
 * floors to whole seconds — the display never shows a fraction of one. */
export function formatTimeUs(us: number): string {
  if (!(us >= 0))
    return '--:--';
  const totalSec = Math.floor(us / 1000000);
  const h = Math.floor(totalSec / 3600);
  const m = Math.floor((totalSec % 3600) / 60);
  const s = totalSec % 60;
  if (h > 0)
    return pad2(h) + ':' + pad2(m) + ':' + pad2(s);
  return pad2(m) + ':' + pad2(s);
}