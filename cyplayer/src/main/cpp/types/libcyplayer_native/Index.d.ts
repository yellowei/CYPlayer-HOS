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

export function avVersion(): string;

export function depsReport(): DepsReport;

export function smbProbe(server: string, share: string, path: string,
                         user?: string, password?: string, domain?: string): SmbProbeResult;
