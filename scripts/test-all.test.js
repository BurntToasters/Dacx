import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { test } from "node:test";

import * as testAll from "./test-all.js";

import {
  flutterTestOutputLooksFailed,
  flutterTestOutputLooksFullyPassed,
  flutterTestRunSucceeded,
} from "./test-all.js";

test("accepts a normal flutter test success summary", () => {
  const output = "00:10 +85: All tests passed!\n";
  assert.equal(flutterTestOutputLooksFullyPassed(output), true);
  assert.equal(flutterTestOutputLooksFailed(output), false);
  assert.equal(flutterTestRunSucceeded(output, 0), true);
});

test("rejects load failures even when the process exits 0", () => {
  const output = [
    'Failed to load "test/screens/player_screen_pump_test.dart":',
    "Compilation failed",
    "00:00 +0 -2: Some tests failed.",
  ].join("\n");
  assert.equal(flutterTestOutputLooksFailed(output), true);
  assert.equal(flutterTestRunSucceeded(output, 0), false);
});

test("rejects progress lines that include a failure count", () => {
  const output =
    "00:52 +924 -1: UpdatePendingMarker writes, reads, and clears pending update marker [E]\n";
  assert.equal(flutterTestOutputLooksFailed(output), true);
  assert.equal(flutterTestRunSucceeded(output, 1), false);
});

test("rejects a zero exit without All tests passed", () => {
  const output = "00:01 +12: loading next file\n";
  assert.equal(flutterTestOutputLooksFullyPassed(output), false);
  assert.equal(flutterTestRunSucceeded(output, 0), false);
});

test("ignores load-failure wording logged by a passing run", () => {
  const output = [
    "01:03 +1000: test/widgets/artwork_test.dart: Artwork shows fallback",
    "Image provider failed to load: file:///missing.png",
    "Failed to load native library mpv-2.dll, using stub",
    "01:05 +1019: All tests passed!",
  ].join("\n");
  assert.equal(flutterTestOutputLooksFailed(output), false);
  assert.equal(flutterTestRunSucceeded(output, 0), true);
});

test("ignores failure wording inside a passing test name", () => {
  const output = [
    "00:04 +12: test/report_test.dart: banner says some tests failed when counts drop",
    "00:05 +13: All tests passed!",
  ].join("\n");
  assert.equal(flutterTestOutputLooksFailed(output), false);
  assert.equal(flutterTestRunSucceeded(output, 0), true);
});

test("ignores a negative-count progress line without [E]", () => {
  const output = [
    "00:52 +924 -1: UpdatePendingMarker writes, reads, and clears pending update marker",
    "00:53 +925: All tests passed!",
  ].join("\n");
  assert.equal(flutterTestOutputLooksFailed(output), false);
  assert.equal(flutterTestRunSucceeded(output, 0), true);
});

test("handles Windows CRLF output", () => {
  const passing =
    "01:04 +1018: dropped files play\r\n01:05 +1019: All tests passed!\r\n";
  assert.equal(flutterTestRunSucceeded(passing, 0), true);

  const failing =
    "00:52 +924 -1: marker test [E]\r\n00:53 +925 -1: Some tests failed.\r\n";
  assert.equal(flutterTestOutputLooksFailed(failing), true);
  assert.equal(flutterTestRunSucceeded(failing, 0), false);
});

test("accepts a passing summary with skipped tests", () => {
  const output = "00:10 +85 ~2: All tests passed!\n";
  assert.equal(flutterTestRunSucceeded(output, 0), true);
});

test("accepts pinned GitHub reporter success with optional skips", () => {
  for (const output of [
    "🎉 1 test passed.\n",
    "🎉 85 tests passed.\r\n",
    "🎉 85 tests passed, 2 skipped.\n",
    "\x1b[32m🎉 85 tests passed.\x1b[0m\n",
  ]) {
    assert.equal(flutterTestRunSucceeded(output, 0), true, output);
    assert.equal(flutterTestRunSucceeded(output, 1), false, output);
  }
});

test("accepts compact success with skipped tests", () => {
  const output =
    "00:10 +85 ~2: 2 skipped tests.\n00:10 +85 ~2: All other tests passed!\n";
  assert.equal(flutterTestRunSucceeded(output, 0), true);
});

test("rejects GitHub failures, all-skipped, and embedded success phrases", () => {
  for (const output of [
    "::error::85 tests passed, 1 failed.\n",
    "🎉 85 tests passed, 1 failed, 2 skipped.\n",
    "🎉 0 tests passed, 2 skipped.\n",
    "00:10 +0 ~2: All tests skipped.\n",
    "log: 🎉 85 tests passed.\n",
    "00:01 +2: banner says 🎉 85 tests passed.\n",
  ]) {
    assert.equal(flutterTestRunSucceeded(output, 0), false, output);
  }
});

test("parses final reporter counts rather than earlier progress", () => {
  const results = testAll.createInitialResults();
  testAll.parseTest(
    "00:01 +2: working\n00:10 +85 ~2: All other tests passed!\n",
    results,
  );
  assert.equal(results.test.passed, 85);
  assert.equal(results.test.failed, 0);
  testAll.parseTest(
    "🎉 12 tests passed.\n::error::13 tests passed, 2 failed, 1 skipped.\n",
    results,
  );
  assert.equal(results.test.passed, 13);
  assert.equal(results.test.failed, 2);
  assert.equal(
    flutterTestRunSucceeded(
      "🎉 12 tests passed.\n::error::13 tests passed, 2 failed.\n",
      0,
    ),
    false,
  );
});

test("rejects a real load failure line on its own", () => {
  const output = [
    '  Failed to load "C:/Users/main/github/DACX/test/foo_test.dart":',
    "  Compilation failed",
  ].join("\n");
  assert.equal(flutterTestOutputLooksFailed(output), true);
  assert.equal(flutterTestRunSucceeded(output, 0), false);
});

test("rejects a failing final summary", () => {
  const output = [
    "00:10 +84: some test",
    "00:11 +84 ~1 -1: Some tests failed.",
  ].join("\n");
  assert.equal(flutterTestOutputLooksFailed(output), true);
  assert.equal(flutterTestRunSucceeded(output, 0), false);
});

test("rejects All tests passed that only appears inside a log line", () => {
  const output = [
    "00:01 +3: test/report_test.dart: prints All tests passed! in the banner",
    "00:02 +4: loading next file",
  ].join("\n");
  assert.equal(flutterTestOutputLooksFullyPassed(output), false);
  assert.equal(flutterTestRunSucceeded(output, 0), false);
});

test("rejects output that stops before the final summary", () => {
  const output =
    "01:03 +1000: test/widgets/transport_controls_test.dart: dropdown\n";
  assert.equal(flutterTestOutputLooksFullyPassed(output), false);
  assert.equal(flutterTestRunSucceeded(output, 0), false);
});

const scriptsDir = dirname(fileURLToPath(import.meta.url));

function withAllStatus(status) {
  const results = testAll.createInitialResults();
  for (const key of Object.keys(results)) results[key].status = status;
  return results;
}

test("a skipped build smoke is SKIP, not PASS", () => {
  const step = testAll.classifyStep({
    name: "build-smoke",
    exitOk: true,
    testOutputOk: true,
    output: "BUILD_SMOKE_SKIPPED: fvm not on PATH\n",
  });
  assert.equal(step.status, "skipped");
  assert.equal(step.reason, "fvm not on PATH");
});

test("a build smoke skip marker with CRLF output is still read", () => {
  assert.equal(
    testAll.buildSmokeSkipReason("BUILD_SMOKE_SKIPPED: DACX_SKIP_BUILD_SMOKE=1\r\n"),
    "DACX_SKIP_BUILD_SMOKE=1",
  );
});

test("a build smoke that built is PASS", () => {
  const step = testAll.classifyStep({
    name: "build-smoke",
    exitOk: true,
    testOutputOk: true,
    output: "Build smoke OK (12.4s).\n",
  });
  assert.equal(step.status, "passed");
});

test("a failed build smoke that printed a skip marker still FAILS", () => {
  const step = testAll.classifyStep({
    name: "build-smoke",
    exitOk: false,
    testOutputOk: true,
    output: "BUILD_SMOKE_SKIPPED: fvm not on PATH\n",
  });
  assert.equal(step.status, "failed");
});

test("check-build-smoke prints one marker line and exits 0 when skipped", () => {
  const run = spawnSync(process.execPath, [resolve(scriptsDir, "check-build-smoke.js")], {
    encoding: "utf8",
    env: { ...process.env, DACX_SKIP_BUILD_SMOKE: "1" },
  });
  assert.equal(run.status, 0);
  const markers = run.stdout
    .split("\n")
    .filter((line) => line.startsWith("BUILD_SMOKE_SKIPPED:"));
  assert.equal(markers.length, 1);
  assert.match(markers[0], /^BUILD_SMOKE_SKIPPED: \S/);
});

test("outdated and cacert are ADVISORY whether they pass or fail", () => {
  for (const name of ["outdated", "cacert"]) {
    for (const exitOk of [true, false]) {
      const step = testAll.classifyStep({
        name,
        exitOk,
        testOutputOk: true,
        output: "",
        advisory: true,
      });
      assert.equal(step.status, "advisory", `${name} exitOk=${exitOk}`);
    }
  }
});

test("a non-advisory step that exits non-zero FAILS", () => {
  const step = testAll.classifyStep({
    name: "outdated",
    exitOk: false,
    testOutputOk: true,
    output: "",
    advisory: false,
  });
  assert.equal(step.status, "failed");
});

test("a failing lint step fails the run", () => {
  const results = withAllStatus("passed");
  results.lint.status = "failed";
  assert.equal(testAll.runExitCode(results), 1);
});

test("the test workflow runs npm run lint as its own step", () => {
  const workflow = readFileSync(
    resolve(scriptsDir, "..", ".github", "workflows", "test.yml"),
    "utf8",
  );
  assert.match(workflow, /^\s+run: npm run lint\s*$/m);
});

test("SKIP and ADVISORY steps do not fail the run", () => {
  const results = withAllStatus("passed");
  results["build-smoke"].status = "skipped";
  results.outdated.status = "advisory";
  results.cacert.status = "advisory";
  assert.equal(testAll.runExitCode(results), 0);
});

test("a real failure still fails the run next to SKIP and ADVISORY", () => {
  const results = withAllStatus("passed");
  results["build-smoke"].status = "skipped";
  results.outdated.status = "advisory";
  results.analyze.status = "failed";
  assert.equal(testAll.runExitCode(results), 1);
});

test("the summary labels SKIP and ADVISORY distinctly from PASS", () => {
  assert.equal(testAll.statusLabel("passed"), "PASS");
  assert.equal(testAll.statusLabel("skipped"), "SKIP");
  assert.equal(testAll.statusLabel("advisory"), "ADVISORY");
});
