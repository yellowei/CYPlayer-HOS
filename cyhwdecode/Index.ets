/*
 * Public surface of @cy/harmonyos-hwdecode — the hardware video decode package.
 *
 * Kept out of @cy/harmonyos-ffmpeg on purpose: the OH_AVCodec backend does not belong to
 * FFmpeg.  The FFmpeg engine loads libcyhwdecode.so at runtime (dlopen) and uses its C API
 * (cyhwdecode.h); this ArkTS surface only exposes identity and the capability probe.
 */
import native from 'libcyhwdecode.so';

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

export function hwDecodeVersion(): string {
  return native.version();
}

/* The OH_AVCodec bring-up ladder (create/setcallback/configure/prepare/start) for AVC,
 * HEVC, AV1 and VP9 on this device.  failed_at = -1 means every step passed. */
export function hwDecodeProbe(): HwProbeResult {
  return native.hwProbe();
}