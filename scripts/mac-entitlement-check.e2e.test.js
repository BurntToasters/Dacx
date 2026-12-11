import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { after, test } from "node:test";
import { fileURLToPath } from "node:url";

// E2E for mac-entitlement-check.failures.md: runs the real helper against a stub
// codesign on PATH (behaviour chosen by DACX_STUB_* env vars) and writes a report.
const skip = process.platform === "win32" ? "codesign checks run on macOS only" : false;
const repoRoot = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const helper = path.join(repoRoot, "scripts", "mac-entitlement-check.sh");
const evidenceRoot = path.join(repoRoot, "test-results", "e2e", "mac-entitlement-check");
const workspace = fs.mkdtempSync(path.join(os.tmpdir(), "dacx-entitlement-check-"));
const bin = path.join(workspace, "bin");
const SANDBOX = "com.apple.security.app-sandbox";
const BUNDLE = "Dacx.app";
const scenarios = [];
const hasShellcheck = spawnSync("shellcheck", ["--version"]).error === undefined;

fs.mkdirSync(bin);
fs.writeFileSync(path.join(bin, "codesign"), `#!/usr/bin/env bash
# Stub codesign. DACX_STUB_FAIL=1 fails; DACX_STUB_KEYS lists comma-separated keys;
# DACX_STUB_PAD_MB appends that many MB after the plist; DACX_STUB_LOG records calls.
[[ -n "\${DACX_STUB_LOG:-}" ]] && echo "$*" >> "$DACX_STUB_LOG"
if [[ "\${DACX_STUB_FAIL:-0}" == "1" ]]; then
  echo "codesign: code object is not signed at all" >&2
  exit 1
fi
keys=""
IFS=',' read -r -a list <<< "\${DACX_STUB_KEYS:-}"
for key in "\${list[@]}"; do
  [[ -n "$key" ]] && keys+="<key>$key</key><true/>"
done
printf '<?xml version="1.0"?><plist version="1.0"><dict>%s</dict></plist>\\n' "$keys"
if [[ -n "\${DACX_STUB_PAD_MB:-}" ]]; then
  head -c "$((DACX_STUB_PAD_MB * 1048576))" /dev/zero | tr '\\0' 'x'
  echo
fi
`, { mode: 0o755 });

function run(name, args, stub = {}) {
  const log = path.join(workspace, `${name}-${crypto.randomUUID()}.log`);
  const env = { ...process.env, PATH: `${bin}${path.delimiter}${process.env.PATH}`, DACX_STUB_LOG: log };
  for (const key of Object.keys(env)) {
    if (key.startsWith("DACX_STUB_") && key !== "DACX_STUB_LOG") delete env[key];
  }
  Object.assign(env, stub);
  const result = spawnSync(helper, args, { cwd: repoRoot, env, encoding: "utf8", maxBuffer: 64 * 1024 * 1024 });
  const calls = fs.existsSync(log) ? fs.readFileSync(log, "utf8").trim().split("\n").filter(Boolean) : [];
  return { status: result.status, stderr: result.stderr ?? "", calls };
}

function record(caseName, args, stub, expectedStatus, run_) {
  scenarios.push({ case: caseName, args, stub, expectedStatus, status: run_.status, codesignCalls: run_.calls.length });
  return run_;
}

test("1. key early in a multi-MB output is still found, every time", { skip }, () => {
  for (let attempt = 1; attempt <= 5; attempt += 1) {
    const stub = { DACX_STUB_KEYS: SANDBOX, DACX_STUB_PAD_MB: "8" };
    const result = record(`1-early-key-run-${attempt}`, [BUNDLE, "must-have", SANDBOX], stub, 0,
      run(`case1-${attempt}`, [BUNDLE, "must-have", SANDBOX], stub));
    assert.equal(result.status, 0, `attempt ${attempt} reported missing: ${result.stderr}`);
  }
});

test("2. codesign -d failure is an error for must-have and must-not-have, never a pass", { skip }, () => {
  for (const mode of ["must-have", "must-not-have"]) {
    const stub = { DACX_STUB_FAIL: "1" };
    const result = record(`2-codesign-fails-${mode}`, [BUNDLE, mode, SANDBOX], stub, 1,
      run(`case2-${mode}`, [BUNDLE, mode, SANDBOX], stub));
    assert.equal(result.status, 1, `${mode} must fail when codesign fails`);
    assert.match(result.stderr, /could not read entitlements from Dacx\.app/);
  }
});

test("3. key absent: must-have fails, must-not-have passes", { skip }, () => {
  const stub = { DACX_STUB_KEYS: "com.apple.other" };
  const mustHave = record("3-absent-must-have", [BUNDLE, "must-have", SANDBOX], stub, 1,
    run("case3-have", [BUNDLE, "must-have", SANDBOX], stub));
  assert.equal(mustHave.status, 1);
  const mustNotHave = record("3-absent-must-not-have", [BUNDLE, "must-not-have", SANDBOX], stub, 0,
    run("case3-not", [BUNDLE, "must-not-have", SANDBOX], stub));
  assert.equal(mustNotHave.status, 0, mustNotHave.stderr);
});

test("4. key present: must-have passes, must-not-have fails", { skip }, () => {
  const stub = { DACX_STUB_KEYS: `com.apple.other,${SANDBOX}` };
  const mustHave = record("4-present-must-have", [BUNDLE, "must-have", SANDBOX], stub, 0,
    run("case4-have", [BUNDLE, "must-have", SANDBOX], stub));
  assert.equal(mustHave.status, 0, mustHave.stderr);
  const mustNotHave = record("4-present-must-not-have", [BUNDLE, "must-not-have", SANDBOX], stub, 1,
    run("case4-not", [BUNDLE, "must-not-have", SANDBOX], stub));
  assert.equal(mustNotHave.status, 1);
  assert.match(mustNotHave.stderr, /must-not-have/);
});

test("5. missing argument or unknown mode prints usage, exits 2, and runs no codesign", { skip }, () => {
  const cases = [
    ["no-args", []],
    ["one-arg", [BUNDLE]],
    ["no-key", [BUNDLE, "must-have"]],
    ["empty-key", [BUNDLE, "must-have", ""]],
    ["unknown-mode", [BUNDLE, "maybe", SANDBOX]],
  ];
  for (const [name, args] of cases) {
    const stub = { DACX_STUB_KEYS: SANDBOX };
    const result = record(`5-${name}`, args, stub, 2, run(`case5-${name}`, args, stub));
    assert.equal(result.status, 2, `${name} must exit 2`);
    assert.match(result.stderr, /Usage/);
    assert.equal(result.calls.length, 0, `${name} must not run codesign`);
  }
});

test("6. no tool|grep -q pipeline remains in the scripts; shellcheck reports no warnings", { skip }, (t) => {
  const scanned = ["scripts/mac-codesign.sh", "scripts/mac-reset-launch-services.sh"];
  for (const file of scanned) {
    const text = fs.readFileSync(path.join(repoRoot, file), "utf8");
    const hits = text.split("\n").filter((line) => /\|\s*grep -q/.test(line));
    scenarios.push({ case: `6-scan-${file}`, pipelineHits: hits.length });
    assert.deepEqual(hits, [], `${file} still pipes into grep -q`);
  }
  if (!hasShellcheck) {
    scenarios.push({ case: "6-shellcheck", skipped: "shellcheck not installed" });
    t.skip("shellcheck not installed");
    return;
  }
  const files = ["scripts/mac-codesign.sh", "scripts/mac-reset-launch-services.sh", "scripts/mac-entitlement-check.sh"];
  const lint = spawnSync("shellcheck", ["-S", "warning", ...files], { cwd: repoRoot, encoding: "utf8" });
  scenarios.push({ case: "6-shellcheck", status: lint.status });
  assert.equal(lint.status, 0, `shellcheck reported:\n${lint.stdout}${lint.stderr}`);
});

after(() => {
  fs.rmSync(workspace, { recursive: true, force: true });
  if (scenarios.length === 0) return;
  fs.mkdirSync(evidenceRoot, { recursive: true });
  const serialized = `${JSON.stringify({ schema: "dacx.mac-entitlement-check.e2e.v1", scenarios }, null, 2)}\n`;
  fs.writeFileSync(path.join(evidenceRoot, "report.json"), serialized);
  const digest = crypto.createHash("sha256").update(serialized).digest("hex");
  fs.writeFileSync(path.join(evidenceRoot, "report.sha256"), `${digest}  report.json\n`);
});
