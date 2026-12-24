/*
 * ArkTS-visible shape of libcyhwdecode.so (@cy/harmonyos-hwdecode).
 * Mirrors cyhw_napi.c's exports.
 */
export interface HwProbeStep {
  step: string;
  result: number;
}

export interface HwProbeCodec {
  mime: string;
  failed_at: number;
  steps: HwProbeStep[];
}

export interface HwProbeResult {
  avc: HwProbeCodec;
  hevc: HwProbeCodec;
  av1: HwProbeCodec;
  vp9: HwProbeCodec;
}

export const version: () => string;

export const hwProbe: () => HwProbeResult;