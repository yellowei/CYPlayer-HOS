import goldenDemuxTest from './GoldenDemux.test';
import goldenDecodeTest from './GoldenDecode.test';
import hwProbeTest from './HwProbe.test';
import hwDecodeTest from './HwDecode.test';
import renderProbeTest from './RenderProbe.test';
import audioSpikeTest from './AudioSpike.test';
import stateMachineTest from './StateMachine.test';
import settingsTest from './Settings.test';
import abilityTest from './Ability.test';

export default function testsuite() {
  // The placeholder runs first on purpose: if the golden suite fails to even load the
  // .so, this one still reports, and "the harness works, the golden is wrong" is a
  // different diagnosis from "nothing in this module runs".
  abilityTest();
  goldenDemuxTest();
  goldenDecodeTest();
  hwProbeTest();
  hwDecodeTest();
  renderProbeTest();
  audioSpikeTest();
  // Task 2.7: the state machine owns native alone (single instance until 2.8), so it runs
  // after the probes and before Settings — Settings is last because it MOVES the global
  // defaults, and a suite that mutates module state gets to be the last one to run.
  stateMachineTest();
  settingsTest();
}
