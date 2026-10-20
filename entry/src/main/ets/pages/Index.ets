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
  @State server: string = '192.168.1.100';
  @State share: string = 'media';
  @State remotePath: string = '/test.mp4';
  @State user: string = 'guest';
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
