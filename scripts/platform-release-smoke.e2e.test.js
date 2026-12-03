import assert from "node:assert/strict";
import crypto from "node:crypto";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const root = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const script = path.join(root, "scripts", "platform-release-smoke.js");

function tempRoot() {
  return fs.mkdtempSync(path.join(os.tmpdir(), "dacx-platform-smoke-"));
}

function run(args, { env = process.env, syntheticLinux = false } = {}) {
  const preload = syntheticLinux
    ? ["--import", 'data:text/javascript,Object.defineProperty(process,"platform",{value:"linux"})']
    : [];
  return spawnSync(process.execPath, [...preload, script, ...args], {
    cwd: root,
    encoding: "utf8",
    windowsHide: true,
    env,
  });
}

function sha256(filePath) {
  return crypto.createHash("sha256").update(fs.readFileSync(filePath)).digest("hex");
}

function packageEvidence(rootDir, artifact, version = "1.0.0") {
  const digest = sha256(artifact);
  const checksums = path.join(rootDir, "SHA256SUMS");
  const metadata = path.join(rootDir, "proof-metadata.json");
  fs.writeFileSync(checksums, `${digest}  ${path.basename(artifact)}\n`, "utf8");
  fs.writeFileSync(
    metadata,
    `${JSON.stringify({
      version,
      artifacts: { [path.basename(artifact)]: { sha256: digest } },
    })}\n`,
    "utf8",
  );
  return { digest, checksums, metadata, version };
}

test("fixture command creates stable WAV/SRT and report hashes", () => {
  const rootDir = tempRoot();
  const fixtureDir = path.join(rootDir, "fixtures");
  const reportPath = path.join(rootDir, "fixture-report.json");

  const first = run([
    "fixtures",
    "--output",
    fixtureDir,
    "--report",
    reportPath,
  ]);
  assert.equal(first.status, 0, first.stderr || first.stdout);

  const report = JSON.parse(fs.readFileSync(reportPath, "utf8"));
  assert.equal(report.schema, "dacx.e2e.fixture.v1");
  assert.equal(report.status, "passed");
  assert.deepEqual(
    report.files.map((entry) => entry.name),
    ["release-smoke.wav", "release-smoke.srt"],
  );
  for (const entry of report.files) {
    assert.match(entry.sha256, /^[a-f0-9]{64}$/);
    assert.ok(fs.statSync(path.join(fixtureDir, entry.name)).size > 0);
  }

  const secondDir = path.join(rootDir, "fixtures-second");
  const secondReportPath = path.join(rootDir, "fixture-report-second.json");
  const second = run([
    "fixtures",
    "--output",
    secondDir,
    "--report",
    secondReportPath,
  ]);
  assert.equal(second.status, 0, second.stderr || second.stdout);
  const secondReport = JSON.parse(fs.readFileSync(secondReportPath, "utf8"));
  assert.deepEqual(
    secondReport.files.map((entry) => entry.sha256),
    report.files.map((entry) => entry.sha256),
  );
});

test("package command fails closed when candidate artifact is missing", () => {
  const rootDir = tempRoot();
  const reportPath = path.join(rootDir, "package-report.json");
  const result = run([
    "package",
    "--platform",
    process.platform === "win32" ? "win" : process.platform === "darwin" ? "mac" : "linux",
    "--artifact",
    path.join(rootDir, "missing-artifact"),
    "--report",
    reportPath,
    "--no-launch",
    "--version",
    "1.0.0",
  ]);
  assert.notEqual(result.status, 0);
  const report = JSON.parse(fs.readFileSync(reportPath, "utf8"));
  assert.equal(report.status, "failed");
  assert.equal(report.checks.artifact.exists, false);
  assert.match(report.log, /does not exist/i);
  assert.ok(fs.existsSync(`${reportPath}.log`));
});

test("package command marks skipped launch incomplete, never release proof", () => {
  const rootDir = tempRoot();
  const artifact = path.join(rootDir, "candidate.AppImage");
  fs.writeFileSync(artifact, "deterministic candidate");
  const evidence = packageEvidence(rootDir, artifact);
  const reportPath = path.join(rootDir, "package-report.json");
  const result = run([
    "package",
    "--platform",
    "linux",
    "--artifact",
    artifact,
    "--report",
    reportPath,
    "--no-launch",
    "--version",
    evidence.version,
    "--proof-metadata",
    evidence.metadata,
    "--expected-sha256",
    evidence.digest,
    "--checksums",
    evidence.checksums,
  ]);
  assert.equal(result.status, 2, result.stderr || result.stdout);
  const report = JSON.parse(fs.readFileSync(reportPath, "utf8"));
  assert.equal(report.status, "incomplete");
  assert.equal(report.checks.launch.status, "skipped");
  assert.equal(report.releaseProof, false);
  assert.ok(fs.existsSync(`${reportPath}.log`));
});

test("package command rejects unknown artifact format before launch", () => {
  const rootDir = tempRoot();
  const artifact = path.join(rootDir, "candidate.bin");
  fs.writeFileSync(artifact, "not a release package");
  const evidence = packageEvidence(rootDir, artifact);
  const reportPath = path.join(rootDir, "package-report.json");
  const result = run([
    "package",
    "--platform",
    "linux",
    "--artifact",
    artifact,
    "--report",
    reportPath,
    "--no-launch",
    "--version",
    evidence.version,
  ]);
  assert.equal(result.status, 1);
  const report = JSON.parse(fs.readFileSync(reportPath, "utf8"));
  assert.equal(report.status, "failed");
  assert.equal(report.checks.format.status, "failed");
});

test("package proof accepts canonical unversioned names and exposes bound version/schema", () => {
  const rootDir = tempRoot();
  const artifact = path.join(rootDir, "Dacx-Linux-x86_64.AppImage");
  fs.writeFileSync(artifact, "deterministic candidate");
  const evidence = packageEvidence(rootDir, artifact, "1.0.0");
  const reportPath = path.join(rootDir, "package-report.json");
  const result = run([
    "package",
    "--platform",
    "linux",
    "--artifact",
    artifact,
    "--report",
    reportPath,
    "--no-launch",
    "--version",
    evidence.version,
    "--proof-metadata",
    evidence.metadata,
    "--expected-sha256",
    evidence.digest,
    "--checksums",
    evidence.checksums,
  ]);
  assert.equal(result.status, 2, result.stderr || result.stdout);
  const report = JSON.parse(fs.readFileSync(reportPath, "utf8"));
  assert.equal(report.schema, "dacx.e2e.package.v2");
  assert.equal(report.version, evidence.version);
  assert.equal(report.checks.version.status, "passed");
  assert.equal(report.checks.proofMetadata.status, "passed");
  assert.equal(report.artifact.name, "Dacx-Linux-x86_64.AppImage");
  assert.equal(report.releaseProof, false);
});

test("package proof rejects an executable unrelated to the inspected artifact", () => {
  const rootDir = tempRoot();
  const artifact = path.join(rootDir, "Dacx-Linux-x86_64.AppImage");
  const executable = path.join(rootDir, "unrelated-launcher");
  fs.writeFileSync(artifact, "deterministic candidate");
  fs.writeFileSync(executable, "unrelated executable");
  const evidence = packageEvidence(rootDir, artifact);
  const reportPath = path.join(rootDir, "package-report.json");
  const result = run([
    "package",
    "--platform",
    "linux",
    "--artifact",
    artifact,
    "--executable",
    executable,
    "--report",
    reportPath,
    "--no-launch",
    "--version",
    evidence.version,
    "--proof-metadata",
    evidence.metadata,
    "--expected-sha256",
    evidence.digest,
    "--checksums",
    evidence.checksums,
  ]);
  assert.equal(result.status, 1);
  const report = JSON.parse(fs.readFileSync(reportPath, "utf8"));
  assert.equal(report.checks.executableBinding.status, "failed");
  assert.equal(report.releaseProof, false);
});

test("package proof does not turn timeout/process survival into playback proof", () => {
  const rootDir = tempRoot();
  const artifact = path.join(rootDir, "Dacx-Linux-x86_64.AppImage");
  fs.writeFileSync(artifact, "deterministic candidate");
  const evidence = packageEvidence(rootDir, artifact);
  const reportPath = path.join(rootDir, "package-report.json");
  const result = run([
    "package",
    "--platform",
    "linux",
    "--artifact",
    artifact,
    "--report",
    reportPath,
    "--launcher",
    process.execPath,
    "--launch-arg",
    "-e",
    "--launch-arg",
    "setInterval(() => {}, 10000)",
    "--launch-arg",
    "--",
    "--launch-arg",
    "--flatpak-flag",
    "--launch-arg",
    "run.rosie.dacx",
    "--smoke-ms",
    "250",
    "--version",
    evidence.version,
    "--proof-metadata",
    evidence.metadata,
    "--expected-sha256",
    evidence.digest,
    "--checksums",
    evidence.checksums,
  ]);
  assert.equal(result.status, 2, result.stderr || result.stdout);
  const report = JSON.parse(fs.readFileSync(reportPath, "utf8"));
  assert.equal(report.checks.launch.status, "incomplete");
  assert.equal(report.checks.launch.playback.status, "incomplete");
  assert.equal(report.checks.launch.process.timedOut, true);
  assert.match(report.checks.launch.command, /--flatpak-flag/);
  assert.match(report.checks.launch.command, /run\.rosie\.dacx/);
  assert.equal(report.releaseProof, false);
});

test("package proof rejects an app that exits immediately after writing a passing receipt", () => {
  const rootDir = tempRoot();
  const artifact = path.join(rootDir, "Dacx-Linux-x86_64.AppImage");
  const fixture = path.join(rootDir, "release-smoke.wav");
  const playbackReport = path.join(rootDir, "desktop-playback.json");
  fs.writeFileSync(artifact, "deterministic candidate");
  fs.writeFileSync(fixture, "deterministic playback fixture");
  const evidence = packageEvidence(rootDir, artifact);
  const reportPath = path.join(rootDir, "package-report.json");
  const receiptWriter = [
    'const fs = require("node:fs")',
    'const crypto = require("node:crypto")',
    'const fixture = process.env.DACX_E2E_FIXTURE',
    'const sha256 = crypto.createHash("sha256").update(fs.readFileSync(fixture)).digest("hex")',
    'fs.writeFileSync(process.env.DACX_E2E_REPORT, JSON.stringify({schema:"dacx.e2e.desktop-playback.v1",synthetic:true,platform:"linux",version:process.env.DACX_E2E_VERSION,runId:process.env.DACX_E2E_RUN_ID,status:"passed",releaseProof:true,fixture:{sha256},checks:{durationMs:6000,playing:true,error:null,nativeLibraries:{status:"passed",ffmpegVersion:"7.1.1",mpvVersion:"mpv 0.39.0"}}}))',
  ].join(";");
  const result = run([
    "package",
    "--platform",
    "linux",
    "--artifact",
    artifact,
    "--fixture",
    fixture,
    "--playback-report",
    playbackReport,
    "--report",
    reportPath,
    "--launcher",
    process.execPath,
    "--launch-arg",
    "-e",
    "--launch-arg",
    receiptWriter,
    "--smoke-ms",
    "1000",
    "--version",
    evidence.version,
    "--proof-metadata",
    evidence.metadata,
    "--expected-sha256",
    evidence.digest,
    "--checksums",
    evidence.checksums,
  ]);
  assert.notEqual(result.status, 0, result.stderr || result.stdout);
  const report = JSON.parse(fs.readFileSync(reportPath, "utf8"));
  assert.equal(report.checks.launch.playback.status, "passed");
  assert.equal(report.checks.launch.process.status, "failed");
  assert.notEqual(report.checks.launch.status, "passed");
  assert.equal(report.releaseProof, false);
});

test("package proof cleans a child process tree after a timeout", { skip: process.platform !== "win32" }, () => {
  const rootDir = tempRoot();
  const artifact = path.join(rootDir, "Dacx-Linux-x86_64.AppImage");
  const launcher = path.join(rootDir, "tree-launcher.cjs");
  const childPidFile = path.join(rootDir, "child.pid");
  fs.writeFileSync(artifact, "deterministic candidate");
  fs.writeFileSync(
    launcher,
    `const fs = require("node:fs");\nconst { spawn } = require("node:child_process");\nconst child = spawn(process.execPath, ["-e", "setInterval(() => {}, 10000)"], { stdio: "ignore" });\nfs.writeFileSync(${JSON.stringify(childPidFile)}, String(child.pid));\nsetInterval(() => {}, 10000);\n`,
    "utf8",
  );
  const evidence = packageEvidence(rootDir, artifact);
  const reportPath = path.join(rootDir, "package-report.json");
  const result = run([
    "package",
    "--platform",
    "linux",
    "--artifact",
    artifact,
    "--report",
    reportPath,
    "--launcher",
    process.execPath,
    "--launch-arg",
    launcher,
    "--smoke-ms",
    "250",
    "--version",
    evidence.version,
    "--proof-metadata",
    evidence.metadata,
    "--expected-sha256",
    evidence.digest,
    "--checksums",
    evidence.checksums,
  ]);
  assert.equal(result.status, 2, result.stderr || result.stdout);
  const report = JSON.parse(fs.readFileSync(reportPath, "utf8"));
  assert.notEqual(report.checks.launch.cleanup.status, "failed");
  const childPid = Number(fs.readFileSync(childPidFile, "utf8"));
  assert.throws(() => process.kill(childPid, 0));
});

test("tar extraction rejects traversal entries before invoking tar", async () => {
  const { isSafeArchiveEntry } = await import("./platform-release-smoke.js");
  assert.equal(isSafeArchiveEntry("bundle/dacx"), true);
  assert.equal(isSafeArchiveEntry("../outside"), false);
  assert.equal(isSafeArchiveEntry("/absolute/outside"), false);
  assert.equal(isSafeArchiveEntry("bundle/../../outside"), false);
});

test("DMG extraction detaches in finally when bundle copy fails", async () => {
  const { prepareDmgExtraction } = await import("./platform-release-smoke.js");
  const calls = [];
  const staging = tempRoot();
  const result = prepareDmgExtraction({
    artifact: path.join(staging, "Dacx.dmg"),
    staging,
    run: (command, args) => {
      calls.push({ command, args });
      if (command === "hdiutil" && args[0] === "attach") {
        fs.mkdirSync(path.join(staging, "mount", "Dacx.app"), { recursive: true });
        return { code: 0, command: "hdiutil attach", output: "" };
      }
      if (command === "ditto") return { code: 1, command: "ditto", output: "copy failed" };
      return { code: 0, command: "hdiutil detach", output: "" };
    },
    log: [],
  });
  assert.equal(result.status, "failed");
  assert.equal(calls.filter(({ command, args }) => command === "hdiutil" && args[0] === "detach").length, 1);
});

// Failure modes specified before implementation:
// - App ID alone, alternate/extra refs, branch/arch/command overrides, and
//   non-Flatpak launchers must not authorize an uninspected installed app.
// - Missing/malformed metadata, unavailable tools, failed import/init/info, ambiguous output,
//   and candidate/installed ref or commit mismatches must fail before launch.
// - Even with complete synthetic trust/playback, either missing hash input must
//   prevent releaseProof. No real Flatpak installation or trust bypass is used.
test("Flatpak CLI binds the inspected candidate and exact installed ref, failing closed", {
  skip: process.platform === "win32",
}, async (t) => {
  const artifactDir = path.join(root, "test-results", "e2e", "platform-release-smoke");
  fs.mkdirSync(artifactDir, { recursive: true });
  const summaryPath = path.join(artifactDir, "flatpak-binding.json");
  const summary = {
    schema: "dacx.e2e.flatpak-binding.v1",
    command: "node --test scripts/platform-release-smoke.e2e.test.js",
    syntheticToolsAndLinuxHost: true,
    grammarSources: [
      "https://github.com/flatpak/flatpak/blob/main/app/flatpak-builtins-info.c",
      "https://github.com/flatpak/flatpak/blob/main/app/flatpak-builtins-build-import-bundle.c",
      "https://github.com/ostreedev/ostree/blob/main/src/ostree/ot-builtin-init.c",
      "https://github.com/ostreedev/ostree/blob/main/src/ostree/ot-builtin-refs.c",
      "https://github.com/ostreedev/ostree/blob/main/src/ostree/ot-builtin-rev-parse.c",
    ],
    status: "running",
    cases: [],
  };
  const commit = "a".repeat(64);
  const otherCommit = "b".repeat(64);
  const appId = "run.rosie.dacx";
  const ref = `app/${appId}/x86_64/stable`;
  const cases = [
    { name: "matching-commit" },
    { name: "missing-commit", metadataCommit: null, reject: true },
    { name: "malformed-commit", metadataCommit: "abc", reject: true },
    { name: "missing-app-id", appId: null, reject: true },
    { name: "app-id-only", launchArgs: ["run", appId], reject: true },
    { name: "wrong-app-id", launchArgs: ["run", "app/org.other.App/x86_64/stable"], reject: true },
    { name: "extra-ref", launchArgs: ["run", ref, ref], reject: true },
    { name: "arch-override", launchArgs: ["run", "--arch=aarch64", ref], reject: true },
    { name: "branch-override", launchArgs: ["run", "--branch=beta", ref], reject: true },
    { name: "command-override", launchArgs: ["run", "--command=sh", ref], reject: true },
    { name: "not-run", launchArgs: ["info", ref], reject: true },
    { name: "arbitrary-launcher", launcherName: "wrapper", reject: true },
    { name: "missing-tool", missingTool: true, reject: true },
    { name: "ostree-unavailable", ostreeUnavailable: true, reject: true },
    { name: "repo-init-failed", initCode: 1, reject: true },
    { name: "bundle-import-failed", importCode: 1, reject: true },
    { name: "candidate-refs-failed", refsCode: 1, reject: true },
    { name: "candidate-refs-missing", candidateRef: "", reject: true },
    { name: "candidate-refs-ambiguous", candidateRef: `${ref}\n${ref}`, reject: true },
    { name: "candidate-info-failed", candidateCode: 1, reject: true },
    { name: "candidate-commit-missing", candidateCommit: "", reject: true },
    { name: "candidate-commit-mismatch", candidateCommit: otherCommit, reject: true },
    { name: "candidate-commit-ambiguous", candidateCommit: `${commit}\n${commit}`, reject: true },
    { name: "candidate-ref-mismatch", candidateRef: `app/${appId}/aarch64/stable`, reject: true },
    { name: "installed-info-failed", installedCode: 1, reject: true },
    { name: "installed-commit-missing", installedCommit: "", reject: true },
    { name: "installed-commit-mismatch", installedCommit: otherCommit, reject: true },
    { name: "installed-commit-ambiguous", installedCommit: `${commit}\n${otherCommit}`, reject: true },
    { name: "executable-hash-cannot-bypass", metadataCommit: null, executableHash: true, reject: true },
    { name: "missing-expected-hash", omitHash: true },
    { name: "missing-checksums", omitChecksums: true },
  ];
  for (const scenario of cases) {
    await t.test(scenario.name, () => {
      const rootDir = tempRoot();
      const artifact = path.join(rootDir, "Dacx.flatpak");
      const reportPath = path.join(rootDir, "package-report.json");
      const callsPath = path.join(rootDir, "calls.jsonl");
      const launcher = path.join(rootDir, scenario.launcherName ?? "flatpak");
      const playbackReport = path.join(rootDir, "playback.json");
      fs.writeFileSync(artifact, "synthetic Flatpak candidate");
      const evidence = packageEvidence(rootDir, artifact);
      const config = {
        commit, ref, callsPath, artifact, reportDir: rootDir,
        ...scenario,
      };
      const fakeTool = `#!${process.execPath}
const fs = require("node:fs");
const crypto = require("node:crypto");
const path = require("node:path");
const config = ${JSON.stringify(config)};
const args = process.argv.slice(2);
fs.appendFileSync(config.callsPath, JSON.stringify(args) + "\\n");
const invalid = () => { console.error("Unsupported real Flatpak/OSTree command grammar"); process.exit(2); };
if (path.basename(process.argv[1]) === "ostree") {
  if (config.ostreeUnavailable) process.exit(127);
  if (!args[0]?.startsWith("--repo=")) invalid();
  const repo = args[0].slice("--repo=".length);
  if (path.dirname(repo) !== config.reportDir || !path.basename(repo).startsWith(".flatpak-inspection-")) invalid();
  const statePath = path.join(repo, "synthetic-state.json");
  if (args.length === 3 && args[1] === "init" && args[2] === "--mode=archive") {
    if (config.initCode) process.exit(config.initCode);
    fs.mkdirSync(repo, { recursive: true });
    fs.writeFileSync(statePath, JSON.stringify({ initialized: true }));
    process.exit(0);
  }
  const state = JSON.parse(fs.readFileSync(statePath, "utf8"));
  if (!state.imported) invalid();
  if (args.length === 2 && args[1] === "refs") {
    console.log(state.ref);
    process.exit(config.refsCode ?? 0);
  }
  if (args.length === 3 && args[1] === "rev-parse" && args[2] === config.ref) {
    console.log(state.commit);
    process.exit(config.candidateCode ?? 0);
  }
  invalid();
}
if (args[0] === "build-import-bundle") {
  if (args.length !== 3 || args[2] !== config.artifact) invalid();
  const repo = args[1];
  if (path.dirname(repo) !== config.reportDir || !path.basename(repo).startsWith(".flatpak-inspection-")) invalid();
  const statePath = path.join(repo, "synthetic-state.json");
  const state = JSON.parse(fs.readFileSync(statePath, "utf8"));
  if (!state.initialized) invalid();
  if (config.importCode) process.exit(config.importCode);
  fs.writeFileSync(statePath, JSON.stringify({
    ...state, imported: true, ref: config.candidateRef ?? config.ref,
    commit: config.candidateCommit ?? config.commit
  }));
  process.exit(0);
}
if (args[0] === "info") {
  if (args.length !== 3 || args[1] !== "--show-commit" || args[2] !== config.ref) invalid();
  console.log(config.installedCommit ?? config.commit);
  process.exit(config.installedCode ?? 0);
}
if (args[0] !== "run" || args.length !== 3 || args[1] !== config.ref) invalid();
const sha256 = crypto.createHash("sha256").update(fs.readFileSync(process.env.DACX_E2E_FIXTURE)).digest("hex");
fs.writeFileSync(process.env.DACX_E2E_REPORT, JSON.stringify({
  schema: "dacx.e2e.desktop-playback.v1", synthetic: true, platform: "linux", version: process.env.DACX_E2E_VERSION,
  runId: process.env.DACX_E2E_RUN_ID, status: "passed", releaseProof: true,
  fixture: { sha256 }, checks: { durationMs: 6000, playing: true, error: null,
    nativeLibraries: { status: "passed", ffmpegVersion: "7.1.1", mpvVersion: "mpv 0.39.0" } }
}));
setInterval(() => {}, 10000);
`;
      if (!scenario.missingTool) {
        fs.writeFileSync(launcher, fakeTool, { mode: 0o755 });
      }
      fs.writeFileSync(path.join(rootDir, "ostree"), fakeTool, { mode: 0o755 });
      if (!scenario.missingTool) {
        const nonexistentOption = spawnSync(launcher, ["info", "--file", "--show-commit", artifact]);
        assert.equal(nonexistentOption.status, 2, "flatpak info does not support --file");
        fs.rmSync(callsPath);
      }
      const metadata = JSON.parse(fs.readFileSync(evidence.metadata, "utf8"));
      Object.assign(metadata.artifacts[path.basename(artifact)], {
        flatpakAppId: "appId" in scenario ? scenario.appId : appId,
        flatpakCommit: "metadataCommit" in scenario ? scenario.metadataCommit : commit,
      });
      if (scenario.executableHash) metadata.executableSha256 = sha256(launcher);
      fs.writeFileSync(evidence.metadata, JSON.stringify(metadata));
      const gpg = path.join(rootDir, "gpg");
      const signature = path.join(rootDir, "candidate.asc");
      fs.writeFileSync(signature, "synthetic signature");
      fs.writeFileSync(gpg, `#!${process.execPath}\nconsole.log("[GNUPG:] GOODSIG synthetic test");\n`, { mode: 0o755 });
      const args = [
        "package", "--platform", "linux", "--artifact", artifact,
        "--report", reportPath, "--launcher", launcher,
        ...(scenario.launchArgs ?? ["run", ref]).flatMap((arg) => ["--launch-arg", arg]),
        "--playback-report", playbackReport, "--smoke-ms", "2000",
        "--version", evidence.version, "--proof-metadata", evidence.metadata,
        "--signature", signature,
        ...(!scenario.omitHash ? ["--expected-sha256", evidence.digest] : []),
        ...(!scenario.omitChecksums ? ["--checksums", evidence.checksums] : []),
      ];
      const result = run(args, {
        syntheticLinux: true,
        env: { ...process.env, PATH: `${rootDir}${path.delimiter}${process.env.PATH}` },
      });
      const report = JSON.parse(fs.readFileSync(reportPath, "utf8"));
      const calls = fs.existsSync(callsPath)
        ? fs.readFileSync(callsPath, "utf8").trim().split("\n").map(JSON.parse)
        : [];
      const entry = {
        name: scenario.name, reportPath, artifactSha256: sha256(artifact),
        exitCode: result.status, binding: report.checks.executableBinding,
        releaseProof: report.releaseProof, calls, status: "failed",
      };
      summary.cases.push(entry);
      fs.writeFileSync(summaryPath, `${JSON.stringify(summary, null, 2)}\n`);
      assert.equal(report.artifact.sha256, sha256(artifact));
      assert.equal(report.checks.proofMetadata.status, "passed");
      assert.equal(calls.some((args) => args.includes("--file")), false, "never use nonexistent Flatpak --file");
      assert.equal(fs.readdirSync(rootDir).some((entry) => entry.startsWith(".flatpak-inspection-")), false, "inspection repository is cleaned on success and failure");
      if (scenario.reject) {
        assert.notEqual(result.status, 0, result.stderr || result.stdout);
        assert.notEqual(report.checks.executableBinding.status, "passed");
        assert.equal(report.releaseProof, false);
        assert.equal(calls.some((args) => args[0] === "run"), false, "unbound app must not launch");
      } else {
        assert.equal(report.checks.executableBinding.status, "passed");
        assert.equal(report.checks.executableBinding.mode, "flatpak-commit");
        assert.equal(report.checks.executableBinding.flatpakCommit, commit);
        assert.equal(report.checks.executableBinding.artifactCommit, commit);
        assert.equal(report.checks.executableBinding.installedCommit, commit);
        assert.equal(report.checks.executableBinding.ref, ref);
        const imported = calls.find((args) => args[0] === "build-import-bundle");
        assert.ok(imported, "candidate must be imported into an isolated repository");
        assert.equal(imported[2], artifact);
        assert.equal(path.dirname(imported[1]), rootDir);
        const repoArg = `--repo=${imported[1]}`;
        assert.ok(calls.some((args) => JSON.stringify(args) === JSON.stringify([repoArg, "init", "--mode=archive"])));
        assert.ok(calls.some((args) => JSON.stringify(args) === JSON.stringify([repoArg, "refs"])));
        assert.ok(calls.some((args) => JSON.stringify(args) === JSON.stringify([repoArg, "rev-parse", ref])));
        assert.ok(calls.some((args) => JSON.stringify(args) === JSON.stringify(["info", "--show-commit", ref])));
        assert.deepEqual(calls.find((args) => args[0] === "run")?.slice(0, 2), ["run", ref]);
        assert.equal(report.checks.launch.status, "passed", report.log);
        assert.equal(report.checks.trust[0].status, "passed");
        const complete = !scenario.omitHash && !scenario.omitChecksums;
        assert.equal(report.releaseProof, complete, "both independent hash checks are required");
        assert.equal(result.status, complete ? 0 : 2, result.stderr || result.stdout);
      }
      entry.status = "passed";
      fs.writeFileSync(summaryPath, `${JSON.stringify(summary, null, 2)}\n`);
    });
  }
  summary.status = summary.cases.every((entry) => entry.status === "passed") ? "passed" : "failed";
  fs.writeFileSync(summaryPath, `${JSON.stringify(summary, null, 2)}\n`);
  t.diagnostic(`Verifiable synthetic Flatpak evidence: ${summaryPath}`);
});

// Failure inventory (before receipt gate implementation): unchanged-schema
// legacy receipts, pass-only assertions, false-passed old FFmpeg, missing Linux
// versions, malformed release/git strings, failed library status, and missing or
// mismatched receipt platform cannot authorize playback/release proof.
test("package CLI independently gates synthetic native-library receipt evidence", async (t) => {
  const artifactDir = path.join(root, "test-results", "e2e", "platform-release-smoke");
  fs.mkdirSync(artifactDir, { recursive: true });
  const summaryPath = path.join(artifactDir, "native-library-receipts.json");
  const summary = {
    schema: "dacx.e2e.native-library-receipts.v1", synthetic: true,
    command: "node --test scripts/platform-release-smoke.e2e.test.js",
    status: "running", cases: [],
  };
  const scenarios = [
    { name: "legacy-no-native-libraries", platform: "mac", missingEvidence: true },
    { name: "pass-only", platform: "mac", ffmpegVersion: null },
    { name: "false-passed-mac-6", platform: "mac", ffmpegVersion: "6.0" },
    { name: "false-passed-win-6", platform: "win", ffmpegVersion: "6.0" },
    { name: "below-minor-minimum", platform: "win", ffmpegVersion: "7.0.2" },
    { name: "below-git-minimum", platform: "mac", ffmpegVersion: "N-117621-gabc123" },
    { name: "empty-linux-version", platform: "linux", ffmpegVersion: "" },
    { name: "whitespace-linux-version", platform: "linux", ffmpegVersion: " \n " },
    { name: "malformed-release", platform: "win", ffmpegVersion: "7.1garbage" },
    { name: "malformed-git", platform: "mac", ffmpegVersion: "N-117622-gxyz" },
    { name: "numeric-version", platform: "mac", ffmpegVersion: 7.1 },
    { name: "failed-status", platform: "mac", ffmpegVersion: "7.1.1", nativeStatus: "failed" },
    { name: "missing-platform", platform: "mac", ffmpegVersion: "7.1.1", receiptPlatform: null },
    { name: "wrong-platform", platform: "mac", ffmpegVersion: "6.0", receiptPlatform: "linux" },
    { name: "valid-mac-minimum", platform: "mac", ffmpegVersion: "7.1", passed: true },
    { name: "valid-win-newer", platform: "win", ffmpegVersion: "8.0.1-full_build", passed: true },
    { name: "valid-mac-git-minimum", platform: "mac", ffmpegVersion: "N-117622-gabc123", passed: true },
    { name: "valid-win-git-newer", platform: "win", ffmpegVersion: "N-120000-g123abc", passed: true },
    { name: "valid-linux-distro", platform: "linux", ffmpegVersion: "4.4.2-0ubuntu0.22.04.1", passed: true },
  ];
  for (const scenario of scenarios) {
    await t.test(scenario.name, () => {
      const rootDir = tempRoot();
      const artifact = path.join(rootDir, scenario.platform === "win" ? "Dacx.msi" : scenario.platform === "mac" ? "Dacx.dmg" : "Dacx.AppImage");
      fs.writeFileSync(artifact, "synthetic package, not real release evidence");
      const evidence = packageEvidence(rootDir, artifact);
      const reportPath = path.join(rootDir, "package-report.json");
      const receiptPath = path.join(rootDir, "synthetic-playback.json");
      const nativeLibraries = scenario.missingEvidence ? undefined : {
        status: scenario.nativeStatus ?? "passed",
        ffmpegVersion: scenario.ffmpegVersion, mpvVersion: "mpv 0.39.0",
      };
      const platform = { win: "windows", mac: "macos", linux: "linux" }[scenario.platform];
      const receiptPlatform = "receiptPlatform" in scenario ? scenario.receiptPlatform : platform;
      const receiptWriter = `
        const fs = require("node:fs"), crypto = require("node:crypto");
        const sha256 = crypto.createHash("sha256").update(fs.readFileSync(process.env.DACX_E2E_FIXTURE)).digest("hex");
        fs.writeFileSync(process.env.DACX_E2E_REPORT, JSON.stringify({
          schema: "dacx.e2e.desktop-playback.v1", synthetic: true,
          platform: ${JSON.stringify(receiptPlatform)},
          version: process.env.DACX_E2E_VERSION, runId: process.env.DACX_E2E_RUN_ID,
          status: "passed", releaseProof: true, fixture: { sha256 },
          checks: { durationMs: 6000, playing: true, error: null,
            nativeLibraries: ${JSON.stringify(nativeLibraries) ?? "undefined"} }
        }));
      `;
      const result = run([
        "package", "--platform", scenario.platform, "--artifact", artifact,
        "--report", reportPath, "--playback-report", receiptPath,
        "--launcher", process.execPath, "--launch-arg", "-e", "--launch-arg", receiptWriter,
        "--smoke-ms", "2000", "--version", evidence.version,
        "--proof-metadata", evidence.metadata, "--expected-sha256", evidence.digest,
        "--checksums", evidence.checksums,
      ], { syntheticLinux: process.platform !== "win32" });
      const report = JSON.parse(fs.readFileSync(reportPath, "utf8"));
      const playback = report.checks.launch.playback;
      const entry = {
        name: scenario.name, reportPath, receiptPath, exitCode: result.status,
        playback, status: "failed",
      };
      summary.cases.push(entry);
      fs.writeFileSync(summaryPath, `${JSON.stringify(summary, null, 2)}\n`);
      assert.equal(playback.status, scenario.passed ? "passed" : "failed", report.log);
      if (nativeLibraries) assert.deepEqual(playback.nativeLibraries, nativeLibraries, "preserve actual receipt evidence");
      if (scenario.passed) assert.equal(playback.platform, platform);
      assert.equal(report.releaseProof, false, "synthetic unrelated launcher cannot certify a package");
      assert.notEqual(result.status, 0);
      entry.status = "passed";
      fs.writeFileSync(summaryPath, `${JSON.stringify(summary, null, 2)}\n`);
    });
  }
  summary.status = summary.cases.every((entry) => entry.status === "passed") ? "passed" : "failed";
  fs.writeFileSync(summaryPath, `${JSON.stringify(summary, null, 2)}\n`);
  t.diagnostic(`Synthetic native-library receipt evidence: ${summaryPath}`);
});
