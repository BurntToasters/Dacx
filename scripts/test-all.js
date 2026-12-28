import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, resolve } from "node:path";
import crossSpawn from "cross-spawn";
import { isDirectExecution } from "./direct-execution.js";

const __filename = fileURLToPath(import.meta.url);
const __dirname = dirname(__filename);
const packageJsonPath = resolve(__dirname, "..", "package.json");
const packageJson = JSON.parse(readFileSync(packageJsonPath, "utf8"));
const appVersion = packageJson.version ?? "unknown";
const scriptVersion = "1.0.0";

const colors = {
  reset: "\x1b[0m",
  bold: "\x1b[1m",
  blue: "\x1b[34m",
  green: "\x1b[32m",
  red: "\x1b[31m",
  yellow: "\x1b[33m",
};
const defaultTimeoutMs = 300_000;
const okStatuses = new Set(["passed", "skipped", "advisory"]);

export function createInitialResults() {
  return {
    "version-sync": { status: "pending" },
    "pub-get": { status: "pending" },
    static: { status: "pending" },
    hygiene: { status: "pending" },
    "metainfo-idempotency": { status: "pending" },
    analyze: { status: "pending" },
    format: { status: "pending" },
    lint: { status: "pending" },
    test: { status: "pending", passed: null, failed: null },
    coverage: { status: "pending" },
    "build-smoke": { status: "pending" },
    outdated: { status: "pending" },
    cacert: { status: "pending" },
  };
}

export function stripAnsi(value) {
  return value.replace(/\x1B\[[0-?]*[ -/]*[@-~]/g, "");
}

// Matches the runner's closing line, e.g. "01:05 +1019 ~2 -1: Some tests failed."
const flutterSummaryLine =
  /^(?:\d+:\d+\s+\+(\d+)(?:\s+~\d+)?(?:\s+-(\d+))?:\s+(All (?:other )?tests passed!|Some tests failed\.|All tests skipped\.)|(?:🎉 |::error::)(\d+) tests? passed(?:, (\d+) failed)?(?:, \d+ skipped)?\.)\s*$/gm;

function lastFlutterSummary(clean) {
  const matches = [...clean.matchAll(flutterSummaryLine)];
  if (!matches.length) return null;
  const [, legacyPassed, legacyFailed, message, githubPassed, githubFailed] =
    matches[matches.length - 1];
  const count = Number(legacyPassed ?? githubPassed);
  const failed = Number(legacyFailed ?? githubFailed ?? 0);
  return {
    count,
    failed,
    passed:
      count > 0 &&
      failed === 0 &&
      !matches[matches.length - 1][0].startsWith("::error::") &&
      (githubPassed !== undefined ||
        /^All (?:other )?tests passed!$/.test(message)),
  };
}

export function flutterTestOutputLooksFailed(output) {
  const clean = stripAnsi(output);
  // Match the test runner's own load error, not any app or plugin log that
  // happens to say "failed to load" (e.g. native library probes on Windows).
  if (/^\s*Failed to load ".*":/m.test(clean)) return true;
  // Only failed test lines carry the [E] marker. A bare negative count can
  // appear in a progress line whose test ultimately passes, which used to
  // report a green run as failed.
  if (/^\d+:\d+\s+\+\d+(?:\s+~\d+)?\s+-\d+:.*\[E\]\s*$/m.test(clean)) {
    return true;
  }
  if (/^::error::\d+ tests? passed(?:,.*)?\.\s*$/m.test(clean)) return true;
  const summary = lastFlutterSummary(clean);
  return summary !== null && !summary.passed;
}

export function flutterTestOutputLooksFullyPassed(output) {
  return lastFlutterSummary(stripAnsi(output))?.passed === true;
}

export function flutterTestRunSucceeded(output, exitStatus) {
  return (
    exitStatus === 0 &&
    flutterTestOutputLooksFullyPassed(output) &&
    !flutterTestOutputLooksFailed(output)
  );
}

function printTail(output) {
  const cleanOutput = stripAnsi(output).trim();
  if (!cleanOutput) return;
  const lines = cleanOutput.split("\n");
  const tail = lines.slice(-20).join("\n");
  console.log(`${colors.red}${tail}${colors.reset}`);
}

export function parseTest(output, results) {
  const cleanOutput = stripAnsi(output);
  const summary = lastFlutterSummary(cleanOutput);
  if (summary !== null) {
    results.test.passed = summary.count;
    results.test.failed = summary.failed;
    return;
  }
  const passedMatch = cleanOutput.match(/(\d+)\s+tests?\s+passed/i);
  const failedMatch = cleanOutput.match(/(\d+)\s+tests?\s+failed/i);
  const allPassedMatch = cleanOutput.match(/All\s+(\d+)\s+tests?\s+passed/i);
  const allPassedNoCount = /All\s+tests?\s+passed!?/i.test(cleanOutput);
  const progressMatches = [...cleanOutput.matchAll(/\+(\d+):/g)];
  const lastProgressCount = progressMatches.length
    ? parseInt(progressMatches[progressMatches.length - 1][1], 10)
    : null;

  if (allPassedMatch) {
    results.test.passed = parseInt(allPassedMatch[1], 10);
    results.test.failed = 0;
  } else if (allPassedNoCount) {
    results.test.passed = passedMatch
      ? parseInt(passedMatch[1], 10)
      : lastProgressCount;
    results.test.failed = 0;
  } else {
    results.test.passed = passedMatch ? parseInt(passedMatch[1], 10) : null;
    results.test.failed = failedMatch ? parseInt(failedMatch[1], 10) : 0;
  }
}

// Returns the reason from a "BUILD_SMOKE_SKIPPED: <reason>" line, or null.
export function buildSmokeSkipReason(output) {
  const match = stripAnsi(output).match(/^BUILD_SMOKE_SKIPPED:[ \t]*(.+?)\s*$/m);
  return match ? match[1] : null;
}

// Advisory steps never fail. A skip marker only counts on a zero exit.
export function classifyStep({
  name,
  exitOk,
  testOutputOk = true,
  output = "",
  advisory = false,
}) {
  if (advisory) return { status: "advisory" };
  if (!exitOk || !testOutputOk) return { status: "failed" };
  const reason = name === "build-smoke" ? buildSmokeSkipReason(output) : null;
  if (reason) return { status: "skipped", reason };
  return { status: "passed" };
}

export function statusLabel(status) {
  const labels = { passed: "PASS", skipped: "SKIP", advisory: "ADVISORY" };
  return labels[status] ?? "FAIL";
}

export function runExitCode(results) {
  return Object.values(results).every((result) => okStatuses.has(result.status))
    ? 0
    : 1;
}

function runCommand(name, command, args, parser, results, options = {}) {
  console.log(`${colors.blue}${colors.bold}Running ${name}...${colors.reset}`);
  const timeout = options.timeout ?? defaultTimeoutMs;
  const run = crossSpawn.sync(command, args, {
    encoding: "utf8",
    stdio: "pipe",
    windowsHide: true,
    timeout,
  });

  const output = `${run.stdout || ""}${run.stderr || ""}`;
  if (parser) parser(output, results);

  const exitOk = !run.error && run.status === 0;
  const testOutputOk =
    name !== "test" || flutterTestRunSucceeded(output, run.status ?? 1);
  const step = classifyStep({
    name,
    exitOk,
    testOutputOk,
    output,
    advisory: options.advisory,
  });
  results[name].status = step.status;
  if (step.status === "passed") {
    console.log(`${colors.green}✓ ${name} passed${colors.reset}\n`);
    return true;
  }
  if (step.status === "skipped") {
    console.log(
      `${colors.blue}⏭  ${name} skipped (${step.reason})${colors.reset}\n`,
    );
    return true;
  }

  const reason = run.error
    ? run.error.message
    : run.status === null
      ? `signal ${run.signal || "unknown"}`
      : name === "test" && exitOk && !testOutputOk
        ? "test output missing All tests passed or contains failures"
        : `exit code ${run.status}`;
  if (step.status === "advisory") {
    const detail = exitOk ? "" : ` (${reason})`;
    console.log(`${colors.yellow}⚠ ${name} advisory${detail}${colors.reset}`);
    if (!exitOk) printTail(output);
    console.log("");
    return true;
  }

  console.log(`${colors.red}✗ ${name} failed (${reason})${colors.reset}`);
  printTail(output);
  console.log("");
  return false;
}

function printBanner() {
  console.log(`${colors.bold}${colors.blue}
╔══════════════════════════════════════╗
║         Dacx TEST SUITE              ║
╚══════════════════════════════════════╝
Dacx Version: ${appVersion}
Script Version: ${scriptVersion}
${colors.reset}`);
}

function printSummary(results) {
  console.log(`${colors.bold}${colors.blue}
╔══════════════════════════════════════╗
║               SUMMARY                ║
╚══════════════════════════════════════╝
${colors.reset}`);

  function fmt(name) {
    const status = results[name].status;
    const label = statusLabel(status);
    if (status === "passed") return `${colors.green}✓ ${label}${colors.reset}`;
    if (status === "skipped") return `${colors.blue}⏭  ${label}${colors.reset}`;
    if (status === "advisory") return `${colors.yellow}⚠ ${label}${colors.reset}`;
    return `${colors.red}✗ ${label}${colors.reset}`;
  }

  console.log(`${colors.bold}Version sync:${colors.reset} ${fmt("version-sync")}`);
  console.log(`${colors.bold}Pub get:${colors.reset}      ${fmt("pub-get")}`);
  console.log(`${colors.bold}Static:${colors.reset}       ${fmt("static")}`);
  console.log(`${colors.bold}Hygiene:${colors.reset}      ${fmt("hygiene")}`);
  console.log(`${colors.bold}Metainfo:${colors.reset}     ${fmt("metainfo-idempotency")}`);
  console.log(`${colors.bold}Analyze:${colors.reset}      ${fmt("analyze")}`);
  console.log(`${colors.bold}Format:${colors.reset}       ${fmt("format")}`);
  console.log(`${colors.bold}Lint:${colors.reset}         ${fmt("lint")}`);
  console.log(
    `${colors.bold}Tests:${colors.reset}        ${fmt("test")} (${
      results.test.passed ?? "n/a"
    } passed${
      results.test.failed && results.test.failed > 0
        ? `, ${results.test.failed} failed`
        : ""
    })`,
  );
  console.log(`${colors.bold}Coverage:${colors.reset}     ${fmt("coverage")}`);
  console.log(`${colors.bold}Build smoke:${colors.reset}  ${fmt("build-smoke")}`);
  console.log(`${colors.bold}Outdated:${colors.reset}     ${fmt("outdated")}`);
  console.log(`${colors.bold}CA bundle:${colors.reset}   ${fmt("cacert")}`);

  console.log("");
  const exitCode = runExitCode(results);
  if (exitCode === 0) {
    console.log(
      `${colors.green}${colors.bold}✓ All checks passed.${colors.reset}`,
    );
    return exitCode;
  }

  console.log(
    `${colors.red}${colors.bold}✗ Some checks failed. Review output above.${colors.reset}`,
  );
  return exitCode;
}

function main() {
  const results = createInitialResults();
  printBanner();

  runCommand(
    "version-sync",
    "node",
    ["scripts/check-version-sync.js"],
    null,
    results,
  );
  runCommand("pub-get", "fvm", ["flutter", "pub", "get", "--enforce-lockfile"], null, results);
  runCommand("static", "node", ["scripts/check-static.js"], null, results);
  runCommand("hygiene", "node", ["scripts/check-hygiene.js"], null, results);
  runCommand(
    "metainfo-idempotency",
    "node",
    ["scripts/check-metainfo-idempotency.js"],
    null,
    results,
  );
  runCommand("analyze", "fvm", ["dart", "analyze"], null, results);
  runCommand("lint", "npm", ["run", "lint"], null, results);
  runCommand(
    "format",
    "fvm",
    [
      "dart",
      "format",
      "--output=none",
      "--set-exit-if-changed",
      "lib/",
      "test/",
      "integration_test/",
    ],
    null,
    results,
  );
  if (process.env.DACX_SKIP_COVERAGE === "1") {
    runCommand(
      "test",
      "fvm",
      ["flutter", "test", "--reporter=expanded"],
      parseTest,
      results,
    );
    results.coverage.status = "skipped";
    console.log(
      `${colors.blue}⏭  coverage skipped (DACX_SKIP_COVERAGE=1)${colors.reset}\n`,
    );
  } else {
    const testPassed = runCommand(
      "test",
      "fvm",
      ["flutter", "test", "--coverage", "--reporter=expanded"],
      parseTest,
      results,
    );
    if (testPassed) {
      runCommand(
        "coverage",
        "node",
        ["scripts/check-coverage.js"],
        null,
        results,
      );
    } else {
      results.coverage.status = "skipped";
      console.log(
        `${colors.blue}⏭  coverage skipped (tests failed)${colors.reset}\n`,
      );
    }
  }

  if (process.env.DACX_SKIP_BUILD_SMOKE === "1") {
    results["build-smoke"].status = "skipped";
    console.log(
      `${colors.blue}⏭  build-smoke skipped (DACX_SKIP_BUILD_SMOKE=1)${colors.reset}\n`,
    );
  } else {
    runCommand(
      "build-smoke",
      "node",
      ["scripts/check-build-smoke.js"],
      null,
      results,
      { timeout: 600_000 },
    );
  }

  if (process.env.DACX_SKIP_OUTDATED === "1") {
    results.outdated.status = "skipped";
    console.log(
      `${colors.blue}⏭  outdated skipped (DACX_SKIP_OUTDATED=1)${colors.reset}\n`,
    );
  } else {
    runCommand(
      "outdated",
      "node",
      ["scripts/check-outdated.js"],
      null,
      results,
      { advisory: true },
    );
  }

  if (process.env.DACX_SKIP_CACERT_CHECK === "1") {
    results.cacert.status = "skipped";
    console.log(
      `${colors.blue}⏭  cacert skipped (DACX_SKIP_CACERT_CHECK=1)${colors.reset}\n`,
    );
  } else {
    runCommand("cacert", "node", ["scripts/check-cacert.js"], null, results, {
      advisory: true,
    });
  }

  return printSummary(results);
}

if (isDirectExecution(import.meta.url)) {
  process.exit(main());
}
