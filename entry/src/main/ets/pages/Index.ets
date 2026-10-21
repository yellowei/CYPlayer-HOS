/*
 * Demo page — task 1.3's blank page plus task 1.2's two probes.
 *
 * The probe fields are editable rather than hardcoded on purpose: the device half of 1.2
 * is "the log shows both outputs", and that needs a real share on the tester's network.
 * Recompiling to change a server name is not a verification harness.
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { CYPLAYER_SCAFFOLD, avVersion, depsReport, smbProbe, DepsReport, SmbProbeResult } from 'cyplayer';

const DOMAIN = 0xC123;
const TAG = 'cyplayer-demo';

@Entry
@Component
struct Index {
  @State scaffold: boolean = CYPLAYER_SCAFFOLD;
  @State ffmpeg: string = '(not probed)';
  @State deps: string = '(not probed)';
  @State probeOut: string = '(not probed)';
  /* Defaults now point at a real, reachable target — the fields are still editable, but
   * on a 2 GB emulator guest the input method gets killed (measured: ImsaKit OnImeDied),
   * so typing is not a reliable path here.  smbProbe exercises the AVIO bridge
   * (connect/auth/open/read/AVSEEK_SIZE) and never reaches a demuxer, so the file's first
   * 16 bytes and its exact size are the checkable part — probe.bin (arbitrary bytes, written
   * 2026-10-21) and test.mp4 (the reference project's own file, a real ftypisom container,
   * 20955211 bytes) are both in the share and both were predicted in advance before running.
   *
   * The user is the interactive account of the box acting as the server, not 'guest':
   * measured 2026-10-21, the built-in Guest is disabled here (error 1331, "this account is
   * currently disabled"), and a blank password cannot authenticate over the network at all
   * because LimitBlankPasswordUse=1 restricts local blank passwords to console logon — the
   * host's own 'net use' succeeding proves nothing there, it reuses the interactive token.
   * So the password below is the tester's to fill in, and it is the one value that must not
   * be committed; on 2026-10-21 it was set as the default for the run and reverted after. */
  @State server: string = '192.168.50.208';
  @State share: string = 'share';
  @State remotePath: string = 'test.mp4';
  @State user: string = 'yellowei';
  @State password: string = '';

  build() {
    Column({ space: 8 }) {
      Text('CYPlayer scaffold')
        .fontSize(24)
        .fontWeight(FontWeight.Bold)
      Text('HAR import OK: ' + this.scaffold)
        .fontSize(14)

      Divider().margin({ top: 8, bottom: 8 })

      Button('avVersion()')
        .onClick(() => {
          this.ffmpeg = avVersion();
          hilog.info(DOMAIN, TAG, 'avVersion() -> %{public}s', this.ffmpeg);
        })
      Text('av_version_info: ' + this.ffmpeg)
        .fontSize(14)

      Button('depsReport()')
        .onClick(() => {
          const d: DepsReport = depsReport();
          this.deps = `ffmpeg=${d.ffmpeg} mbedtls=${d.mbedtls} zlib=${d.zlib} sonic=${d.sonic}`;
          hilog.info(DOMAIN, TAG, 'depsReport() -> %{public}s', this.deps);
        })
      Text(this.deps)
        .fontSize(14)

      Divider().margin({ top: 8, bottom: 8 })

      TextInput({ text: this.server, placeholder: 'server host[:port]' })
        .onChange((v: string) => { this.server = v; })
      TextInput({ text: this.share, placeholder: 'share' })
        .onChange((v: string) => { this.share = v; })
      TextInput({ text: this.remotePath, placeholder: 'path inside the share' })
        .onChange((v: string) => { this.remotePath = v; })
      Row({ space: 8 }) {
        TextInput({ text: this.user, placeholder: 'user' })
          .layoutWeight(1)
          .onChange((v: string) => { this.user = v; })
        TextInput({ text: this.password, placeholder: 'password' })
          .layoutWeight(1)
          .onChange((v: string) => { this.password = v; })
      }

      Button('smbProbe() — the D3 bridge')
        .onClick(() => {
          try {
            const r: SmbProbeResult = smbProbe(this.server, this.share, this.remotePath,
              this.user, this.password);
            this.probeOut = `size=${r.size} head=${r.head}`;
            hilog.info(DOMAIN, TAG, 'smbProbe() -> %{public}s', this.probeOut);
          } catch (e) {
            this.probeOut = 'FAILED: ' + (e as Error).message;
            hilog.error(DOMAIN, TAG, 'smbProbe() -> %{public}s', this.probeOut);
          }
        })
      Text(this.probeOut)
        .fontSize(14)
    }
    .width('100%')
    .height('100%')
    .padding(16)
    .alignItems(HorizontalAlign.Start)
  }
}
