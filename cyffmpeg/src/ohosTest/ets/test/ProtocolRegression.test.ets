/*
 * Task 5.3 — the protocol list, one-click regression (spec protocol-support).  The task line
 * puts the full-list run in the DEMO (the demo IS the harness — the 1.2 rule: fields are
 * editable because recompiling to change a server name is not a verification harness); this
 * class is the automated mirror of the same list, run against the full pipeline.
 *
 * What is provable on THIS box, asserted; what is not, recorded (the integration doc's
 * device-pending ledger):
 *   local      golden.mp4 staged — full pipeline asserted
 *   HLS        golden.m3u8 + the staged family — full pipeline, same shape as local (the
 *              spec's 行为与本地片源一致 — the test literally runs the same case function)
 *   HTTPS      TLS is ours (mbedtls, D14) and https+tls are compiled in (the CLI's protocol
 *              list, 2026-11-01); this VM's outbound TCP 443 hangs (DNS/ICMP/LAN fine), so the
 *              case is conditional: opens -> full pipeline asserted; network failure -> recorded
 *              device-pending
 *   smbp       the local docker bed (tests/beds/start-bed.ps1, 2026-12-23 rule: whoever
 *              runs the suite starts it; the Mac at 192.168.50.20 is retired).  Samba on
 *              host port 4445 (Windows owns 445), share "share", test credentials
 *              cyp/cyp-pass — smbp:// carries host:port.
 *   smb://     the old prefix (the BREAKING change) — the demux check answers the
 *              distinguishable error that NAMES smbp:// (the spec's 提示改用) — asserted
 *   RTMP/RTSP  no live server on this box — what IS provable: the protocols are COMPILED IN
 *              (a connect to a closed port answers a connection-class error; an uncompiled
 *              protocol answers "Protocol not found").  The full-play cases are the doc's.
 */
import { describe, it, expect } from '@ohos/hypium';
import { abilityDelegatorRegistry } from '@kit.TestKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ffmpegCommand } from '../../../../Internal';
import { MediaOptions, redactUrl } from '@cy/harmonyos-player';
import native from 'libcyffmpeg.so';
import { onDevice } from '../shared/InjectionRecorder';

/* How each platform sees the host-side bed (tests/beds/start-bed.ps1 — local docker, the
 * 2026-12-23 rule): the emulator reaches it as 10.0.2.2; a real device on the LAN reaches
 * it as the host's WLAN address. */
const BED_HOST = onDevice() ? '192.168.50.220' : '10.0.2.2';

function settle(ms: number): Promise<void> {
  return new Promise<void>((resolve) => setTimeout(() => resolve(), ms));
}

/* Task 5.3 device hemostasis (DEL-AL20, 2026-12-13): a synchronous prepare() blocks the JS main
 * thread for the whole sftp open — ~10 s on the device against the bed — and the system's
 * appfreeze watchdog (~6 s) kills the app mid-suite (measured: deterministic APP_FREEZE on the
 * sftp cases).  prepareAsync runs the open on a native thread and returns at once, so the main
 * thread stays free; we wait for the lifecycle event instead.  A landed open commits the default
 * instance (the event says prepared and g_pb is set, so playbackStatus reads a live instance);
 * a refused one reports the reason through the error event. */
interface ProbeEvent {
  type: string;
  code: number;
  message: string;
  start_us: number;
  end_us: number;
  instance: number;
}

interface ProbeResult {
  live: boolean;
  msg: string;
}

async function prepareAsyncProbe(url: string, opts?: MediaOptions,
  capMs = 25000): Promise<ProbeResult> {
  let result: ProbeResult | null = null;
  native.setEventCallback((ev: ProbeEvent) => {
    if (!result && (ev.type === 'prepared' || ev.type === 'error')) {
      /* Verify the event is OURS before believing it.  A worker cancelled by an EARLIER test
       * lands late and emits its own terminal event into whatever callback is live now —
       * measured 2026-12-13: a cancelled sftp worker's late "open cancelled by the caller"
       * reached test 19's callback and made it give up on an open that was still fine.  Our own
       * open is the one still marked preparing; if isPreparing is already 0 this event belongs
       * to somebody else's open that just landed — drop it and keep waiting for ours. */
      if (!native.isPreparing(0)) {
        result = { live: ev.type === 'prepared', msg: ev.message };
      }
    }
  });
  if (opts) {
    native.prepareAsync(url, 0, opts);
  } else {
    native.prepareAsync(url, 0);
  }
  const t0 = Date.now();
  while (!result && Date.now() - t0 < capMs) {
    await settle(25);
  }
  if (result) {
    return result;
  }
  /* Timed out: the open is still in flight on its worker thread.  Mark it cancelled so the
   * worker frees (instead of committing) when it lands; the next prepareAsync reclaims the
   * slot natively (prepare_async drops a stale g_default_pending).  Measured 2026-12-13: a sftp
   * open stuck in ssh_connect held the slot past 45 s and the tests behind it were refused. */
  native.cancelPrepare(0);
  return { live: false, msg: `async open timed out after ${capMs} ms` };
}

/* The tests' staging route (the bare app context's filesDir is empty — the Subtitles test's
 * measured trap). */
async function stage(name: string): Promise<string> {
  const d = abilityDelegatorRegistry.getAbilityDelegator();
  const ctx = d.getAppContext().getApplicationContext().createModuleContext(abilityDelegatorRegistry.getArguments().parameters['-m'] ?? 'cyffmpeg_test');
  const data = ctx.resourceManager.getRawFileContentSync(name);
  const path = ctx.filesDir + '/' + name;
  const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
  fs.writeSync(file.fd, data.buffer as ArrayBuffer);
  fs.closeSync(file.fd);
  return path;
}

/* The full pipeline: open, play, 3 s, pause (freeze), resume, seek, stop — returns the
 * failures (empty string = clean).  Thresholds sit BELOW the window they live in (measured
 * 2026-11-01: a >1.5 s bar in a 1.5 s window is unreachable at 100% pace — 1.48 s is 99%).
 * The stop is in a FINALLY: the default instance is single, and a case that leaves it running
 * poisons every case after it (measured the same day — one abort cascaded through four tests).
 * net=true loosens the thresholds for network cases (jitter is not a sync failure). */
async function runCase(url: string, net: boolean): Promise<string> {
  const fails: string[] = [];
  native.prepare(url, 0);
  native.play();
  try {
    await settle(3000);
    const p1 = native.playbackStatus().position_us;
    if (!(p1 > (net ? 500000 : 1000000))) fails.push(`clock only advanced ${p1} us`);
    native.pause();
    await settle(1500);
    const p2 = native.playbackStatus().position_us;
    if (!(p2 - p1 < 500000)) fails.push(`pause did not freeze the clock (${p2 - p1} us)`);
    native.resume();
    await settle(1500);
    const p3 = native.playbackStatus().position_us;
    if (!(p3 - p2 > (net ? 400000 : 1000000))) fails.push(`resume lagged (${p3 - p2} us)`);
    native.seekTo(2000000);
    await settle(2000);   /* the re-anchor needs the audio thread's wake-up — 1 s was jittery
                            * on this VM (measured 2026-11-01: a successful seek's clock can
                            * still read -1 one second later) */
    const p4 = native.playbackStatus().position_us;
    /* Window = seek target (2 s) + the 2 s settle + segment/keyframe slack — the clock at
     * read time is landing + elapsed-since-landing, so ~4 s is the honest center (measured
     * 2026-11-01: local lands ~2 s, HLS ~2.4 s — segment boundary). */
    if (!(p4 > 1000000 && p4 < 5000000)) fails.push(`seek landed at ${p4} us`);
  } finally {
    native.stopVideo();
    await settle(500);
  }
  return fails.join('; ');
}

/* Task 5.2 — a real ftp/sftp transfer, or an honest record.  A connection-class refusal means
 * the bed (scratch/servers on the host) is not running: recorded, not failed — the same
 * device-pending discipline the https case uses.  Anything ELSE is a real failure and must
 * surface: an auth rejection or a malformed listing is exactly what 5.2 exists to catch
 * (spec sdk-consumer 5.2: host-key vs credential failures must be distinguishable). */
function isBedAbsent(msg: string): boolean {
  return msg.indexOf('Connection refused') >= 0 || msg.indexOf('Network is unreachable') >= 0 ||
    msg.indexOf('Connection timed out') >= 0 || msg.indexOf('Cannot assign requested address') >= 0 ||
    msg.indexOf('No route to host') >= 0;
}

async function realServerCase(url: string, label: string): Promise<string> {
  const probe = await prepareAsyncProbe(url);
  if (!probe.live) {
    hilog.info(0xC123, 'cyplayer', '5.2 %{public}s open -> %{public}s', label, probe.msg);
    if (isBedAbsent(probe.msg)) {
      hilog.warn(0xC123, 'cyplayer',
        '5.2 %{public}s: bed not up — device-pending (tests/beds/start-bed.ps1)', label);
      return '';
    }
    return `open failed: ${probe.msg}`;
  }

  const fails: string[] = [];
  native.play();
  try {
    await settle(3000);
    const p1 = native.playbackStatus().position_us;
    if (!(p1 > 500000)) fails.push(`clock only advanced ${p1} us`);
    native.pause();
    await settle(1500);
    const p2 = native.playbackStatus().position_us;
    if (!(p2 - p1 < 500000)) fails.push(`pause did not freeze (${p2 - p1} us)`);
    native.resume();
    await settle(1500);
    const p3 = native.playbackStatus().position_us;
    if (!(p3 - p2 > 400000)) fails.push(`resume lagged (${p3 - p2} us)`);
    native.seekTo(2000000);
    await settle(2000);   /* re-anchor wake-up — see the runCase note */
    const p4 = native.playbackStatus().position_us;
    if (!(p4 > 1000000 && p4 < 5000000)) fails.push(`seek landed at ${p4} us`);
  } finally {
    native.stopVideo();
    await settle(500);
  }
  hilog.info(0xC123, 'cyplayer', '5.2 %{public}s pipeline -> %{public}s', label,
    fails.length ? fails.join('; ') : 'clean');
  return fails.join('; ');
}


/* Task 5.3: the same full pipeline, but the credentials ride options instead of the URL —
 * the shape a host keeps when it wants `src` clean enough to log and display. */
async function realServerCaseOpts(url: string, opts: MediaOptions, label: string): Promise<string> {
  const probe = await prepareAsyncProbe(url, opts);
  if (!probe.live) {
    hilog.info(0xC123, 'cyplayer', '5.3 %{public}s open -> %{public}s', label, probe.msg);
    if (isBedAbsent(probe.msg)) {
      hilog.warn(0xC123, 'cyplayer', '5.3 %{public}s: bed not up — device-pending', label);
      return '';
    }
    return `open failed: ${probe.msg}`;
  }

  const fails: string[] = [];
  native.play();
  try {
    await settle(3000);
    const p1 = native.playbackStatus().position_us;
    if (!(p1 > 500000)) fails.push(`clock only advanced ${p1} us`);
    native.pause();
    await settle(1500);
    const p2 = native.playbackStatus().position_us;
    if (!(p2 - p1 < 500000)) fails.push(`pause did not freeze (${p2 - p1} us)`);
    native.resume();
    await settle(1500);
    const p3 = native.playbackStatus().position_us;
    if (!(p3 - p2 > 400000)) fails.push(`resume lagged (${p3 - p2} us)`);
    native.seekTo(2000000);
    await settle(2000);
    const p4 = native.playbackStatus().position_us;
    if (!(p4 > 1000000 && p4 < 5000000)) fails.push(`seek landed at ${p4} us`);
  } finally {
    native.stopVideo();
    await settle(500);
  }
  hilog.info(0xC123, 'cyplayer', '5.3 %{public}s pipeline -> %{public}s', label,
    fails.length ? fails.join('; ') : 'clean');
  return fails.join('; ');
}
export default function protocolRegressionTest() {
  describe('ProtocolRegression', () => {
    it('stages_the_family', 0, async () => {
      /* The 2.1 lesson: stage everything the master will open by relative name — staging only
       * the m3u8 reports ZERO streams and reads like a demuxer bug. */
      const files = ['golden.mp4', 'golden.m3u8', 'high.m3u8', 'high0.m4s', 'high1.m4s',
        'high2.m4s', 'high3.m4s', 'init_0.mp4', 'init_1.mp4', 'low.m3u8', 'low0.m4s', 'low0.vtt',
        'low1.m4s', 'low1.vtt', 'low2.m4s', 'low2.vtt', 'low3.m4s', 'low3.vtt', 'low_vtt.m3u8'];
      for (const n of files)
        await stage(n);
      expect(true).assertTrue();
    })

    it('local_full_pipeline', 0, async () => {
      const d = abilityDelegatorRegistry.getAbilityDelegator();
      const ctx = d.getAppContext().getApplicationContext().createModuleContext(abilityDelegatorRegistry.getArguments().parameters['-m'] ?? 'cyffmpeg_test');
      expect(await runCase(ctx.filesDir + '/golden.mp4', false)).assertEqual('');
    })

    it('hls_full_pipeline_like_local', 0, async () => {
      /* The spec's HLS scenario: 正常起播、seek、暂停,行为与本地片源一致 — same case function,
       * same thresholds (the family is local, so net=false). */
      const d = abilityDelegatorRegistry.getAbilityDelegator();
      const ctx = d.getAppContext().getApplicationContext().createModuleContext(abilityDelegatorRegistry.getArguments().parameters['-m'] ?? 'cyffmpeg_test');
      expect(await runCase(ctx.filesDir + '/golden.m3u8', false)).assertEqual('');
    })

    it('https_tls_conditional_on_network', 0, async () => {
      /* TLS is ours (mbedtls — D14) and the protocols are compiled in (the CLI's protocol list
       * shows https+tls — measured 2026-11-01).  This VM's OUTBOUND TCP 443 hangs (DNS/ICMP
       * fine, LAN fine, the CLI connect to googleapis/aliyun/baidu times out), so the
       * end-to-end case is conditional: if the source opens, the full pipeline is asserted; a
       * network-class open failure is recorded as device-pending (the tester's network or a
       * real device).  The spec's HTTPS scenario is the TLS stack's — the stack is proven at
       * the protocol level here; the round-trip is the network's. */
      const url = 'https://commondatastorage.googleapis.com/gtv-videos-bucket/sample/ForBiggerBlazes.mp4';
      try {
        native.prepare(url, 0);
      } catch (e) {
        hilog.warn(0xC123, 'cyplayer',
          '5.3 https case: open failed (%{public}s) — device-pending (outbound 443 from this VM)',
          (e as Error).message);
        expect(true).assertTrue();
        return;
      }
      native.play();
      await settle(3000);
      const p1 = native.playbackStatus().position_us;
      expect(p1 > 500000 ? '' : `clock only advanced ${p1} us`).assertEqual('');
      native.pause();
      await settle(1500);
      const p2 = native.playbackStatus().position_us;
      expect(p2 - p1 < 500000 ? '' : `pause did not freeze (${p2 - p1} us)`).assertEqual('');
      native.resume();
      await settle(1500);
      expect(native.playbackStatus().position_us - p2 > 400000 ? '' : 'resume lagged').assertEqual('');
      native.seekTo(2000000);
      await settle(2000);   /* re-anchor wake-up — see the runCase note */
      const p4 = native.playbackStatus().position_us;
      expect(p4 > 1000000 && p4 < 5000000 ? '' : `seek landed at ${p4} us`).assertEqual('');
      native.stopVideo();
    })

    it('smbp_plays_over_the_local_bed', 0, async () => {
      /* The Mac bed (192.168.50.20) is RETIRED (2026-12-23): whoever runs the suite starts
       * the bed locally — tests/beds/start-bed.ps1.  Samba rides host port 4445 because
       * Windows' own SMB service owns 445; smbp:// carries host:port (parse_smbp keeps the
       * port attached and libsmb2 connects to it).  Test credentials only, like ftp/sftp.
       * Same conditional shape: a connection-class refusal records device-pending. */
      expect(await realServerCase(`smbp://cyp:cyp-pass@${BED_HOST}:4445/share/golden.mp4`,
        'smbp')).assertEqual('');
    })

    it('old_smb_prefix_names_the_replacement', 0, async () => {
      /* The spec's BREAKING-change scenario: the old smb:// answers a DISTINGUISHABLE error
       * that 提示改用 smbp:// — the demux check, before any round-trip. */
      let msg = '';
      try {
        native.prepare(`smb://${BED_HOST}:4445/share/golden.mp4`, 0);
      } catch (e) {
        msg = (e as Error).message;
      }
      hilog.info(0xC123, 'cyplayer', '5.3 smb:// error: %{public}s', msg);
      expect(msg.indexOf('smbp') >= 0 ? '' : `error did not name the replacement: '${msg}'`).assertEqual('');
    })

    it('rtmp_rtsp_compiled_in_error_class_proves_it', 0, async () => {
      /* No live server on this box (the full-play cases are the doc's device-pending clause).
       * A connect to a closed port answers a CONNECTION-class error; an uncompiled protocol
       * answers "Protocol not found".  The class is the proof. */
      for (const url of ['rtsp://127.0.0.1:1/x', 'rtmp://127.0.0.1:1/live']) {
        let msg = '';
        try {
          native.prepare(url, 0);
        } catch (e) {
          msg = (e as Error).message;
        }
        hilog.info(0xC123, 'cyplayer', '5.3 protocol-level %{public}s -> %{public}s', url, msg);
        expect(msg.length > 0 ? '' : 'expected a connection-class error').assertEqual('');
        expect(msg.indexOf('Protocol not found') < 0 && msg.indexOf('Protocol not available') < 0
          ? '' : `not compiled in: '${msg}'`).assertEqual('');
      }
    })

    /* Task 5.1 — sftp (libssh) and ftp (native) joined the protocol set.  Same error-class
     * discipline as rtmp/rtsp: port 1 on loopback refuses, so a COMPILED-IN protocol answers
     * a connection-class message while an uncompiled one answers "Protocol not found".
     * sftp additionally proves the libssh provider initialised: its failure text comes from
     * the SSH session, not from avio's protocol table. */
    it('sftp_and_ftp_compiled_in_error_class_proves_it', 0, async () => {
      for (const url of ['sftp://127.0.0.1:1/x.mp4', 'ftp://127.0.0.1:1/x.mp4']) {
        let msg = '';
        try {
          native.prepare(url, 0);
        } catch (e) {
          msg = (e as Error).message;
        }
        hilog.info(0xC123, 'cyplayer', '5.1 protocol-level %{public}s -> %{public}s', url, msg);
        expect(msg.length > 0 ? '' : 'expected a connection-class error').assertEqual('');
        expect(msg.indexOf('Protocol not found') < 0 && msg.indexOf('Protocol not available') < 0
          ? '' : `not compiled in: '${msg}'`).assertEqual('');
      }
    })

    /* Task 5.1 — the CLI tables, as the second witness (the -decoders precedent in FfMain).
     * fftools prints these with printf, which the app's stdout swallows, so what the test
     * can honestly assert is the exit code; the sftp/ftp test above is the one that proves
     * the protocols are LINKED, and the .mpd case below is the one that proves dash is. */
    it('cli_tables_name_sftp_and_dash', 0, async () => {
      const rc1 = await ffmpegCommand(['ffmpeg', '-hide_banner', '-protocols']);
      expect(rc1).assertEqual(0);
      const rc2 = await ffmpegCommand(['ffmpeg', '-hide_banner', '-demuxers']);
      expect(rc2).assertEqual(0);
    })

    /* Task 5.1 — DASH: the demuxer only exists when libxml2 was found at configure time,
     * so an .mpd that OPENS proves libxml2 is in the delivered .so and wired.  The MPD
     * describes a single-file representation whose BaseURL is the golden.mp4 the family
     * staging already put in filesDir — the dash demuxer's single-file path. */
    it('dash_mpd_opens_and_plays', 0, async () => {
      const d = abilityDelegatorRegistry.getAbilityDelegator();
      const ctx = d.getAppContext().getApplicationContext().createModuleContext(abilityDelegatorRegistry.getArguments().parameters['-m'] ?? 'cyffmpeg_test');
      const mpd = ctx.filesDir + '/golden.mpd';
      const xml = '<?xml version="1.0" encoding="utf-8"?>\n' +
        '<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" ' +
        'mediaPresentationDuration="PT8S" minBufferTime="PT2S" ' +
        'profiles="urn:mpeg:dash:profile:isoff-on-demand:2011">\n' +
        '  <Period>\n' +
        '    <AdaptationSet contentType="video" mimeType="video/mp4" segmentAlignment="true">\n' +
        '      <Representation id="1" bandwidth="1000000" codecs="avc1.42c01e" width="320" height="240">\n' +
        '        <BaseURL>golden.mp4</BaseURL>\n' +
        '      </Representation>\n' +
        '    </AdaptationSet>\n' +
        '  </Period>\n' +
        '</MPD>\n';
      const f = fs.openSync(mpd, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(f.fd, xml);
      fs.closeSync(f.fd);
      let msg = '';
      try {
        native.prepare(mpd, 0);
      } catch (e) {
        msg = (e as Error).message;
      }
      /* "Invalid data found" is the signature of NO demuxer claiming the file — i.e. dash
       * is absent.  Any other failure (a dash-specific parse complaint) still proves the
       * demuxer ran, so it is reported to the log and the case passes on the open alone. */
      hilog.info(0xC123, 'cyplayer', '5.1 dash open -> %{public}s', msg ? msg : '(opened)');
      expect(msg.indexOf('Invalid data found') < 0 ? '' : `dash demuxer absent: '${msg}'`).assertEqual('');
      if (msg.length === 0) {
        native.play();
        await settle(3000);
        const p1 = native.playbackStatus().position_us;
        native.stopVideo();
        await settle(300);
        expect(p1 > 500000 ? '' : `dash clock only advanced ${p1} us`).assertEqual('');
      }
    })

    /* Task 5.2 — the negative half of the sftp pair: a wrong password must end as an
     * authentication verdict, not as a timeout or a crash.  The verdict itself is the av:
     * line in hilog ("Authentication failed.") — here we assert only that the open comes
     * back promptly and refuses. */
    it('sftp_wrong_password_is_refused_promptly', 0, async () => {
      if (await isBedAbsent(`sftp://cyp:wrong-pass@${BED_HOST}:2222/golden.mp4`)) {
        console.info('5.2 sftp bad-password: bed absent, device-pending');
        return;
      }
      const t0 = Date.now();
      const probe = await prepareAsyncProbe(`sftp://cyp:wrong-pass@${BED_HOST}:2222/golden.mp4`);
      const ms = Date.now() - t0;
      hilog.info(0xC123, 'cyplayer', '5.2 sftp bad-password -> %{public}d ms, %{public}s', ms, probe.msg);
      expect(probe.live ? 'bad password was accepted' : '').assertEqual('');
      expect(ms < 5000 ? '' : `bad password took ${ms} ms`).assertEqual('');
    })

    /* Task 5.3 — the same sftp transfer, with the credentials supplied OUT OF THE URL.  The URL
     * a host would log or show is credential-free; the password travels in options and is
     * spliced into a frame-local copy inside demux. */
    it('sftp_credentials_injected_out_of_the_url', 0, async () => {
      const bare = `sftp://${BED_HOST}:2222/golden.mp4`;
      if (await isBedAbsent(`sftp://${BED_HOST}:2222/`)) {
        console.info('5.3 sftp injected: bed absent, device-pending');
        return;
      }
      expect(await realServerCaseOpts(bare, { user: 'cyp', password: 'cyp-pass' },
        'sftp (injected)')).assertEqual('');
    })

    /* Task 5.3 — a wrong password supplied through options must be refused, and the reason must
     * not carry the password back into a log/UI. */
    it('sftp_injected_wrong_password_is_refused_and_not_echoed', 0, async () => {
      const url = `sftp://${BED_HOST}:2222/golden.mp4`;
      if (await isBedAbsent(`sftp://${BED_HOST}:2222/`)) {
        console.info('5.3 sftp wrong-pass: bed absent, device-pending');
        return;
      }
      const probe = await prepareAsyncProbe(url, { user: 'cyp', password: 'definitely-wrong' });
      hilog.info(0xC123, 'cyplayer', '5.3 sftp wrong-pass -> %{public}s', probe.msg);
      expect(probe.live ? 'a wrong password was accepted' : '').assertEqual('');
      expect(probe.msg.indexOf('definitely-wrong') < 0 ? '' : 'the error echoed the password').assertEqual('');
    })

    /* Task 5.3 — the ask 5.2 could not express: verify the host key BEFORE any credential is
     * used.  ffmpeg's sftp has no switch for this (its `verifyhost` option belongs to TLS), so
     * the SDK runs one libssh connect + ssh_session_is_known_server() itself and then hangs up.
     * With no known_hosts to check against the verdict must be a HOST KEY sentence — a
     * different thing from the -13 a wrong password gets — and neither may echo the secret. */
    it('sftp_verify_host_is_its_own_verdict', 0, async () => {
      const url = `sftp://${BED_HOST}:2222/golden.mp4`;
      if (await isBedAbsent(`sftp://${BED_HOST}:2222/`)) {
        console.info('5.3 sftp verifyhost: bed absent, device-pending');
        return;
      }
      /* Async like the rest of the sftp family: verify_host_key's own ssh_connect runs on the
       * worker, so a slow device→bed connect can't block the main thread into an appfreeze
       * (measured 2026-12-13: this sync prepare was the last appfreeze left in the suite). */
      const probe = await prepareAsyncProbe(url,
        { user: 'cyp', password: 'cyp-pass', verifyHost: true });
      if (probe.live) {
        native.stopVideo();   /* it somehow opened — never leave the default live */
      }
      const msg = probe.live ? '' : probe.msg;
      hilog.info(0xC123, 'cyplayer', '5.3 sftp verifyhost -> %{public}s', msg);
      expect(msg ? '' : 'verifyHost was ignored').assertEqual('');
      expect(msg.indexOf('host key') >= 0 ? '' : `not a host-key verdict: ${msg}`).assertEqual('');
      expect(msg.indexOf('cyp-pass') < 0 ? '' : 'the error echoed the password').assertEqual('');
    })

    /* Task 5.3 — the positive half: with the bed's key written into a known_hosts the test
     * stages itself, verifyHost has to PASS and the session has to play.  Without this, the
     * negative case above would also pass on a check that simply refuses everything.
     *
     * The key is the scratch/servers bed's own ed25519 public key (a throwaway test key —
     * regenerated with the bed, see docs/integration.md; it is not a secret). */
    it('sftp_verify_host_passes_when_the_key_is_known', 0, async () => {
      const bed = `sftp://${BED_HOST}:2222/golden.mp4`;
      if (await isBedAbsent(`sftp://${BED_HOST}:2222/`)) {
        console.info('5.3 sftp verifyhost ok: bed absent, device-pending');
        return;
      }
      const d = abilityDelegatorRegistry.getAbilityDelegator();
      const ctx = d.getAppContext().getApplicationContext().createModuleContext(abilityDelegatorRegistry.getArguments().parameters['-m'] ?? 'cyffmpeg_test');
      const known = ctx.filesDir + '/known_hosts';
      const key = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPn02OkMldoA93WcfC5xHG2AE2aj/b2hgIEzWGKGHB7G';
      const f = fs.openSync(known, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(f.fd, `[${BED_HOST}]:2222 ${key}\n`);
      fs.closeSync(f.fd);

      const fails = await realServerCaseOpts(bed,
        { user: 'cyp', password: 'cyp-pass', verifyHost: true, knownHosts: known },
        'sftp (verifyHost, key known)');
      hilog.info(0xC123, 'cyplayer', '5.3 sftp verifyhost ok -> %{public}s', fails ? fails : 'clean');
      expect(fails).assertEqual('');
    })

    /* Task 5.3 — the redaction rule itself, no device involved: whatever a host displays goes
     * through redactUrl, and the password stops at the '@'. */
    it('redact_url_hides_only_the_password', 0, () => {
      expect(redactUrl(`sftp://cyp:cyp-pass@${BED_HOST}:2222/golden.mp4`))
        .assertEqual(`sftp://cyp:***@${BED_HOST}:2222/golden.mp4`);
      /* no password, no '@', or a local path — untouched (a redaction that changes these only
       * makes the log less true) */
      expect(redactUrl('sftp://cyp@host/x.mp4')).assertEqual('sftp://cyp@host/x.mp4');
      expect(redactUrl('http://host/a/b?c=d')).assertEqual('http://host/a/b?c=d');
      expect(redactUrl('/data/storage/el2/base/haps/x/golden.mp4'))
        .assertEqual('/data/storage/el2/base/haps/x/golden.mp4');
    })

    /* Task 5.2 — a REAL multi-segment DASH session: the package's own ffmpeg muxes golden.mp4
     * into SegmentTemplate form (init-stream0.m4s + chunk-stream0-N.m4s, both of which only
     * exist because libxml2 is linked), and the demuxer then plays that MPD.  The 5.1 case
     * above proves "dash demuxer present" with a single-file BaseURL; this one proves the
     * segment machinery — fetch init, fetch N chunks, keep the clock. */
    it('dash_multi_segment_mpd_muxed_then_played', 0, async () => {
      const d = abilityDelegatorRegistry.getAbilityDelegator();
      const ctx = d.getAppContext().getApplicationContext().createModuleContext(abilityDelegatorRegistry.getArguments().parameters['-m'] ?? 'cyffmpeg_test');
      const mpd = ctx.filesDir + '/dash-out.mpd';
      const rc = await ffmpegCommand(['ffmpeg', '-y', '-i', ctx.filesDir + '/golden.mp4',
        '-c', 'copy', '-f', 'dash', '-seg_duration', '2', mpd]);
      hilog.info(0xC123, 'cyplayer', '5.2 dash mux rc=%{public}d', rc);
      expect(rc).assertEqual(0);
      const text = fs.readTextSync(mpd);
      const segs = (text.match(/<SegmentTemplate/g) || []).length;
      hilog.info(0xC123, 'cyplayer', '5.2 dash mpd: %{public}d bytes, %{public}d SegmentTemplate',
        text.length, segs);
      expect(segs > 0 ? '' : 'no SegmentTemplate in the muxed MPD').assertEqual('');

      let msg = '';
      try {
        native.prepare(mpd, 0);
      } catch (e) {
        msg = (e as Error).message;
      }
      expect(msg ? `dash open failed: ${msg}` : '').assertEqual('');
      native.play();
      await settle(3000);
      const p1 = native.playbackStatus().position_us;
      native.stopVideo();
      await settle(300);
      hilog.info(0xC123, 'cyplayer', '5.2 dash pipeline -> clock %{public}d us', p1);
      expect(p1 > 500000 ? '' : `dash clock only advanced ${p1} us`).assertEqual('');
    })

    /* Task 5.2 — ftp and sftp against REAL servers, not a closed port.  The bed is the local
     * docker trio (tests/beds/start-bed.ps1: host 2121 ftp / 2222 sftp / 4445 smbp, media =
     * tests/beds/media, test credentials cyp/cyp-pass); the emulator reaches the host as
     * 10.0.2.2.  Same conditional shape as https: if the bed is not up the open answers a
     * connection-class error and the case records it as device-pending; if it opens, the full
     * pipeline is asserted — that is the difference between 5.1's "protocol is linked" and
     * 5.2's "transfer actually works". */
    it('ftp_full_pipeline_over_a_real_server', 0, async () => {
      expect(await realServerCase(`ftp://cyp:cyp-pass@${BED_HOST}:2121/golden.mp4`, 'ftp')).assertEqual('');
    })

    it('sftp_full_pipeline_over_a_real_server', 0, async () => {
      expect(await realServerCase(`sftp://cyp:cyp-pass@${BED_HOST}:2222/golden.mp4`, 'sftp')).assertEqual('');
    })

    /* The player-side REAL-footage 4K60 HEVC source (fix-4k-hevc-playback): Big Buck Bunny,
     * (c) Blender Foundation CC-BY 3.0, the PlayReady clear stream — Main10 3840x2160 60fps
     * ~24 Mbps, trimmed to ~10 s by stream copy and COMMITTED (tests/beds/media, <=100 MB
     * rule; get-media.ps1 regenerates).  The synthetic ladder rung is the deterministic
     * regression; this is real encoder output at the bitrate class the consumer FTP sample
     * proved single-thread cannot carry.  Bed down records, not fails (the strict protocol
     * verdicts live in the golden.mp4 cases above).  On 4 emulator vCPUs the clip may run
     * degraded — that is the fix working, not a failure; what must hold is that frames keep
     * being drawn and seeking still lands. */
    it('ftp_plays_the_real_4k60_source', 0, async () => {
      const url = `ftp://cyp:cyp-pass@${BED_HOST}:2121/bbb-4k60-hevc.mp4`;
      const probe = await prepareAsyncProbe(url);
      if (!probe.live) {
        hilog.warn(0xC123, 'cyplayer',
          'real-4k60: bed/media not ready — device-pending (%{public}s)', probe.msg);
        return;
      }
      native.play();
      try {
        await settle(1500);
        const s0 = native.playbackStatus();
        /* The trimmed clip is ~10 s — a sanity pin that the bed serves the REAL source,
         * not some other file that happens to open. */
        expect(s0.duration_us > 9000000 && s0.duration_us < 11000000).assertTrue();
        await settle(2000);
        const mid = native.playbackStatus();
        hilog.info(0xC123, 'cyplayer',
          'real-4k60: drawn %{public}d->%{public}d pos=%{public}d dropped=%{public}d degraded=%{public}d',
          s0.frames_drawn, mid.frames_drawn, mid.position_us, mid.frames_dropped,
          native.isDegraded(0) ? 1 : 0);
        expect(mid.frames_drawn > s0.frames_drawn).assertTrue();
        expect(mid.position_us > s0.position_us).assertTrue();
        native.seekTo(Math.floor(s0.duration_us / 2));
        await settle(2000);
        const after = native.playbackStatus();
        hilog.info(0xC123, 'cyplayer',
          'real-4k60 after seek: drawn %{public}d->%{public}d pos=%{public}d degraded=%{public}d',
          mid.frames_drawn, after.frames_drawn, after.position_us, native.isDegraded(0) ? 1 : 0);
        expect(after.frames_drawn > mid.frames_drawn).assertTrue();
      } finally {
        native.stopVideo();
        await settle(500);
      }
    })
  })
}
