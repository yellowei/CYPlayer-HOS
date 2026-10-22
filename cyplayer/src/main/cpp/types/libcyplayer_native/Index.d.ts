/*
 * ArkTS-visible shape of libcyplayer_native.so.
 *
 * This file is the contract the ArkTS side compiles against; the C side is
 * cyplayer_napi.c.  They are kept in the same commit on purpose — a drift here is a
 * runtime undefined, not a compile error.
 */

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

/* One enumerated stream.  The field names are the C struct's fields verbatim — see
 * cyplayer/src/main/cpp/demux.h — and the golden baseline in tests/golden/expected.json is
 * written with these same names so the ArkTS comparison is field-for-field.  A mapping layer
 * between the two is where a test starts agreeing with itself. */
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

export function avVersion(): string;

export function depsReport(): DepsReport;

export function smbProbe(server: string, share: string, path: string,
                         user?: string, password?: string, domain?: string): SmbProbeResult;

export function probeStreams(url: string): ProbeResult;
