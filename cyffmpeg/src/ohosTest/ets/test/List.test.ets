import kernelShapeTest from './KernelShape.test';
import statusContractTest from './StatusContract.test';
import goldenDemuxTest from './GoldenDemux.test';
import goldenDecodeTest from './GoldenDecode.test';
import hwProbeTest from './HwProbe.test';
import hwDecodeTest from './HwDecode.test';
import hwPlaybackTest from './HwPlayback.test';
import codecLadderTest from './CodecLadder.test';
import degradationTest from './Degradation.test';
import playback4k60Test from './Playback4K60.test';
import renderProbeTest from './RenderProbe.test';
import audioSpikeTest from './AudioSpike.test';
import subtitleGoldenTest from './SubtitleGolden.test';
import audioTrackTest from './AudioTrack.test';
import screenshotTest from './Screenshot.test';
import protocolRegressionTest from './ProtocolRegression.test';

/* split-cyffmpeg-engine (task 4.2): the native-heavy suites live here now — they need the
 * engine's .so (libcyffmpeg.so) and run kernel B.  ProtocolRegression runs last: it takes the
 * native event callback for its probes, and putting it last keeps that from stomping the
 * bridge the other suites' kernels rely on. */

export default function testsuite() {
  kernelShapeTest();
  statusContractTest();
  goldenDemuxTest();
  goldenDecodeTest();
  hwProbeTest();
  hwDecodeTest();
  hwPlaybackTest();
  codecLadderTest();
  degradationTest();
  playback4k60Test();
  renderProbeTest();
  audioSpikeTest();
  subtitleGoldenTest();
  audioTrackTest();
  screenshotTest();
  protocolRegressionTest();
}
