/*
 * Public export surface for the cyplayer HAR.
 *
 * The scaffold export is what task 1.3's demo uses to prove HAR import works.  The three
 * functions below are task 1.2's spike surface — thin pass-throughs, deliberately, so the
 * ArkTS shape stays the thing under test and not a wrapper.
 *
 * The interfaces here mirror src/main/cpp/types/libcyplayer_native/Index.d.ts by hand.
 * That duplication is on purpose: it keeps the published ArkTS API independent of the
 * .so's internal shape.  They are structurally identical, so the compiler accepts the
 * assignment; if they ever diverge it is a compile error, not a runtime undefined.
 */
import native from 'libcyplayer_native.so';

export const CYPLAYER_SCAFFOLD: boolean = true;

export interface DepsReport {
  ffmpeg: string;
  mbedtls: string;
  zlib: string;
  sonic: string;
}

export interface SmbProbeResult {
  size: number;
  head: string;
}

/* Mirrors the .d.ts — see the note at the top of the file. */
export interface StreamInfo {
  index: number;
  codec_type: string;
  codec_name: string;
  profile: string;
  width: number;
  height: number;
  pix_fmt: string;
  sample_rate: number;
  channels: number;
  channel_layout: string;
  duration_us: number;   /* -1 when the container does not report it */
  nb_frames: number;
  language: string;
}

export interface ProbeResult {
  container: string;
  duration_us: number;
  nb_streams: number;
  streams: StreamInfo[];
}

export function avVersion(): string {
  return native.avVersion();
}

export function depsReport(): DepsReport {
  return native.depsReport();
}

export function smbProbe(server: string, share: string, path: string,
                         user?: string, password?: string, domain?: string): SmbProbeResult {
  return native.smbProbe(server, share, path, user, password, domain);
}

export function probeStreams(url: string): ProbeResult {
  return native.probeStreams(url);
}

/* Mirrors the .d.ts — see the note at the top of the file. */
export interface FrameInfo {
  n: number;
  pts_us: number;
  duration_us: number;
  key: number;
  pix_fmt: string;
  pict_type: string;
  width: number;
  height: number;
  sample_fmt: string;
  sample_rate: number;
  channels: number;
  channel_layout: string;
  nb_samples: number;
  checksum: string;
}

/* Mirrors the .d.ts — see the note at the top of the file. */
export interface DecodeStats {
  window_min_us: number;
  window_max_us: number;
  peak_buffered_us: number;
  dropped_nonkey: number;
  shrank: number;
  fell_back: number;   /* mirrors the .d.ts — task 2.3's fallback event, reported once */
}

/* Mirrors the .d.ts — see the note at the top of the file. */
export interface DecodeResult {
  stream_index: number;
  nb_frames: number;
  frames: FrameInfo[];
  stats: DecodeStats;
}

export function decodeStream(url: string, streamIndex: number, windowMinS: number,
                             windowMaxS: number, cap: number,
                             useHw?: boolean): DecodeResult {
  return native.decodeStream(url, streamIndex, windowMinS, windowMaxS, cap, useHw ?? false);
}

/* Mirrors the .d.ts — see the note at the top of the file. */
export interface HwProbeStep {
  step: string;
  result: number;
}

/* Mirrors the .d.ts — see the note at the top of the file. */
export interface HwProbeCodec {
  mime: string;
  steps: HwProbeStep[];
  failed_at: number;
}

/* Mirrors the .d.ts — see the note at the top of the file. */
export interface HwProbeResult {
  avc: HwProbeCodec;
  hevc: HwProbeCodec;
}

export function hwProbe(): HwProbeResult {
  return native.hwProbe();
}
