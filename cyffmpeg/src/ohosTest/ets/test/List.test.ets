/*
 * Task 3.3 (split-cyffmpeg-engine) — the engine test module's suite entry.  TestAbility calls
 * this (Hypium.hypiumTest); it imports and runs the engine's test files.  Right now that is the
 * seed the test split grows from (task 3.3: the shape contract + one prepare/play walk); tasks
 * 4.1/4.2 decide which suites live here vs. in cyplayer and move them in.
 */
import kernelShapeTest from './KernelShape.test';

export default function testsuite() {
  kernelShapeTest();
}
