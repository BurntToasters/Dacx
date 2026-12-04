import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { after, test } from "node:test";
import { fileURLToPath } from "node:url";

// E2E for run-release.failures.md: runs the real CLI with npm replaced by a
// recorder (via npm_execpath) and writes a repeatable report.
const repoRoot = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const cli = path.join(repoRoot, "scripts", "run-release.js");
const evidenceRoot = path.join(repoRoot, "test-results", "e2e", "run-release");
const workspace = fs.mkdtempSync(path.join(os.tmpdir(), "dacx-run-release-"));
const fakeNpm = path.join(workspace, "fake-npm.cjs");
fs.writeFileSync(fakeNpm, `
const fs = require("node:fs");
const args = process.argv.slice(2);
fs.appendFileSync(process.env.DACX_FAKE_NPM_LOG, JSON.stringify({ args, force: process.env.FORCE_UPLOAD ?? null }) + "\\n");
if (args[0] === "run" && args[1] === process.env.DACX_FAKE_NPM_FAIL) process.exit(7);
`);
const scenarios = [];

function release(name, args, extraEnv = {}) {
  const log = path.join(workspace, `${name}.jsonl`);
  const env = { ...process.env, npm_execpath: fakeNpm, DACX_FAKE_NPM_LOG: log, ...extraEnv };
  if (!("FORCE_UPLOAD" in extraEnv)) delete env.FORCE_UPLOAD;
  if (!("DACX_FAKE_NPM_FAIL" in extraEnv)) delete env.DACX_FAKE_NPM_FAIL;
  const result = spawnSync(process.execPath, [cli, ...args], { cwd: repoRoot, env, encoding: "utf8" });
  const calls = fs.existsSync(log)
    ? fs.readFileSync(log, "utf8").trim().split("\n").map((line) => JSON.parse(line))
    : [];
  const steps = calls.map((call) => ({ script: call.args[1], force: call.force }));
  scenarios.push({ name, args, status: result.status, steps });
  return { status: result.status, stderr: result.stderr, steps };
}

const expected = {
  win: { prepare: ["release:prepare"], continueScript: "release:win:continue" },
  mac: { prepare: ["check:mac:toolchain", "release:prepare"], continueScript: "release:mac:continue" },
  linux: { prepare: ["release:prepare"], continueScript: "release:linux:continue" },
};

test("--skip-check sets FORCE_UPLOAD=1 for the continuation only, in either flag position", () => {
  for (const [platform, plan] of Object.entries(expected)) {
    for (const args of [[platform, "--skip-check"], ["--skip-check", platform]]) {
      const run = release(`${platform}-skip-${args[0]}`, args);
      assert.equal(run.status, 0, run.stderr);
      assert.deepEqual(run.steps, [
        ...plan.prepare.map((script) => ({ script, force: null })),
        { script: plan.continueScript, force: "1" },
      ]);
    }
  }
});

test("without --skip-check nothing is injected and an operator FORCE_UPLOAD passes through", () => {
  const plain = release("mac-plain", ["mac"]);
  assert.equal(plain.status, 0, plain.stderr);
  assert.ok(plain.steps.every((step) => step.force === null));
  assert.equal(plain.steps.at(-1).script, "release:mac:continue");

  const operator = release("linux-operator-force", ["linux"], { FORCE_UPLOAD: "0" });
  assert.equal(operator.status, 0, operator.stderr);
  assert.ok(operator.steps.every((step) => step.force === "0"));
});

test("unknown flags and bad platforms fail before any step runs", () => {
  for (const [name, args] of [
    ["typo-flag", ["mac", "--skipcheck"]],
    ["plural-flag", ["mac", "--skip-checks"]],
    ["no-platform", ["--skip-check"]],
    ["two-platforms", ["mac", "win"]],
    ["unknown-platform", ["macos"]],
  ]) {
    const run = release(name, args);
    assert.notEqual(run.status, 0, `${name} must fail`);
    assert.deepEqual(run.steps, [], `${name} must not run a step`);
    assert.match(run.stderr, /Usage|Unknown release flag/);
  }
});

test("a failed step stops the chain with its exit code", () => {
  const failedPrepare = release("mac-prepare-fails", ["mac", "--skip-check"], { DACX_FAKE_NPM_FAIL: "release:prepare" });
  assert.equal(failedPrepare.status, 7);
  assert.deepEqual(failedPrepare.steps.map((step) => step.script), ["check:mac:toolchain", "release:prepare"]);

  const failedContinue = release("win-continue-fails", ["win", "--skip-check"], { DACX_FAKE_NPM_FAIL: "release:win:continue" });
  assert.equal(failedContinue.status, 7);
});

test("package.json routes release:<os> through the runner and keeps each chain's order", () => {
  const scripts = JSON.parse(fs.readFileSync(path.join(repoRoot, "package.json"), "utf8")).scripts;
  for (const platform of Object.keys(expected)) {
    assert.equal(scripts[`release:${platform}`], `node scripts/run-release.js ${platform}`);
  }
  // An alias through `npm run` would swallow `-- --skip-check` as an npm option.
  assert.equal(scripts["release:linux:x64"], "node scripts/run-release.js linux");
  assert.equal(scripts["release:win:continue"],
    "npm run release:draft && npm run build:win && npm run release:package:win && npm run release:sign:gpg && npm run release:finalize");
  assert.equal(scripts["release:mac:continue"],
    "npm run release:wait-draft && npm run build:mac && npm run release:mac:ssh && npm run release:mac:codesign && npm run release:sign:gpg && npm run release:finalize");
  assert.equal(scripts["release:linux:continue"],
    "npm run release:wait-draft && npm run build:linux && npm run release:package:linux && npm run release:sign:gpg && npm run release:finalize");
});

after(() => {
  fs.rmSync(workspace, { recursive: true, force: true });
  fs.mkdirSync(evidenceRoot, { recursive: true });
  const serialized = `${JSON.stringify({ schema: "dacx.run-release.e2e.v1", scenarios }, null, 2)}\n`;
  fs.writeFileSync(path.join(evidenceRoot, "report.json"), serialized);
  const digest = crypto.createHash("sha256").update(serialized).digest("hex");
  fs.writeFileSync(path.join(evidenceRoot, "report.sha256"), `${digest}  report.json\n`);
});
