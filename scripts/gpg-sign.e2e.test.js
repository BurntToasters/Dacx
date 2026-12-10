import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import { createRequire } from "node:module";
import os from "node:os";
import path from "node:path";
import { after, test } from "node:test";
import { fileURLToPath } from "node:url";

// E2E for scripts/gpg-sign.failures.md: runs the real signer in a throwaway repo copy
// with a stub `gh` and `gpg` on PATH. Writes report.json and report.sha256.
const skip = process.platform === "win32" ? "stub gh and gpg are POSIX shebang scripts" : false;
const repoRoot = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const evidenceRoot = path.join(repoRoot, "test-results", "e2e", "gpg-sign");
const workspace = fs.mkdtempSync(path.join(os.tmpdir(), "dacx-gpg-sign-"));
const require = createRequire(import.meta.url);
const { PLATFORM_PROOF_ASSETS } = require("./verify-draft-release.cjs");
const COPIED_SCRIPTS = [
  "gpg-sign.js",
  "direct-execution.js",
  "github-cli.cjs",
  "native-release-proof.cjs",
  "verify-draft-release.cjs",
];
const CHECKSUM_FOR_PLATFORM = {
  windows: "SHA256SUMS-Windows-x64.txt",
  macos: "SHA256SUMS-macOS.txt",
  linux: "SHA256SUMS-Linux-x86_64.txt",
};
const WINDOWS_MANIFEST = ["Dacx-update-manifest-Windows-x64.json", "Dacx-update-manifest-Windows-x64.json.sig"];
const VERSION = "1.0.0";
const TAG = `v${VERSION}`;
const PRIVATE_KEY_B64 = crypto
  .generateKeyPairSync("ed25519")
  .privateKey.export({ type: "pkcs8", format: "der" })
  .toString("base64");
const scenarios = [];

const FAKE_GH = `#!/usr/bin/env node
const fs = require('node:fs');
const path = require('node:path');
const args = process.argv.slice(2);
const statePath = process.env.FAKE_GH_STATE;
if (args[0] === 'auth') process.exit(0);
const state = JSON.parse(fs.readFileSync(statePath, 'utf8'));
const save = () => fs.writeFileSync(statePath, JSON.stringify(state, null, 2));
if (args[0] === 'release' && args[1] === 'upload') {
  state.calls.push({ upload: path.basename(args[args.length - 1]), tag: args[2], clobber: args.includes('--clobber') });
  save();
  return;
}
if (args[0] !== 'api') {
  process.exitCode = 1;
  process.stderr.write('stub gh: unhandled ' + args.join(' '));
  return;
}
const method = args[args.indexOf('--method') + 1];
const url = new URL(args[3], 'https://stub.invalid');
const body = args.includes('--input') ? JSON.parse(fs.readFileSync(0, 'utf8') || '{}') : undefined;
state.calls.push({ method, endpoint: url.pathname + url.search, body });
let out;
const tagMatch = url.pathname.match(/\\/releases\\/tags\\/([^/]+)$/);
if (method === 'GET' && tagMatch) {
  out = state.releases.find((r) => r.tag_name === decodeURIComponent(tagMatch[1]) && !r.draft);
  if (!out) {
    process.exitCode = 1;
    process.stderr.write("stub gh: release not found (HTTP 404)");
  }
} else if (method === 'GET' && /^\\/repos\\/[^/]+\\/[^/]+\\/releases$/.test(url.pathname)) {
  const perPage = Number(url.searchParams.get('per_page') || 30);
  const page = Number(url.searchParams.get('page') || 1);
  out = state.releases.slice((page - 1) * perPage, page * perPage);
} else if (method === 'GET' && /\\/releases\\/\\d+\\/assets$/.test(url.pathname)) {
  out = [];
} else if (method === 'POST' && /^\\/repos\\/[^/]+\\/[^/]+\\/releases$/.test(url.pathname)) {
  out = { id: state.releases.length + 1, assets: [], ...body };
  state.releases.push(out);
} else {
  process.exitCode = 1;
  process.stderr.write('stub gh: unhandled ' + method + ' ' + url.pathname + ' (HTTP 404)');
}
if (process.exitCode !== 1) {
  save();
  process.stdout.write(JSON.stringify(out ?? null));
}
`;

const FAKE_GPG = `#!/usr/bin/env node
const fs = require('node:fs');
const path = require('node:path');
const args = process.argv.slice(2);
if (args[0] === '--version') {
  process.stdout.write('gpg (stub)\\n');
} else {
  try { fs.readFileSync(0); } catch { /* no stdin */ }
  const output = args[args.indexOf('--output') + 1];
  const input = args[args.length - 1];
  fs.appendFileSync(process.env.FAKE_GPG_LOG, JSON.stringify({ input: path.basename(input) }) + '\\n');
  fs.writeFileSync(output, 'stub signature\\n');
}
`;

function writeFixtureFile(root, dirName, entry, defaultBytes) {
  const value = typeof entry === "string" ? { name: entry } : entry;
  const filePath = path.join(root, dirName, value.name);
  fs.mkdirSync(path.dirname(filePath), { recursive: true });
  fs.writeFileSync(filePath, value.bytes ?? defaultBytes(value.name));
  if (value.mtime) fs.utimesSync(filePath, value.mtime, value.mtime);
  return filePath;
}

// Fixture holds the current platform's canonical assets in release/. Extras are added as-is.
function makeFixture({
  platform = "linux",
  releases = [],
  omitRelease = [],
  extraRelease = [],
  extraBuild = [],
} = {}) {
  const base = fs.mkdtempSync(path.join(workspace, "case-"));
  const root = path.join(base, "repo");
  const bin = path.join(base, "bin");
  fs.mkdirSync(path.join(root, "scripts"), { recursive: true });
  fs.mkdirSync(path.join(root, "release"), { recursive: true });
  fs.mkdirSync(path.join(root, "build"), { recursive: true });
  fs.mkdirSync(bin);
  for (const name of COPIED_SCRIPTS) {
    fs.copyFileSync(path.join(repoRoot, "scripts", name), path.join(root, "scripts", name));
  }
  fs.writeFileSync(path.join(root, "package.json"), `${JSON.stringify({ version: VERSION, type: "module" })}\n`);
  for (const name of PLATFORM_PROOF_ASSETS[platform]) {
    if (omitRelease.includes(name)) continue;
    writeFixtureFile(root, "release", {
      name,
      bytes: `canonical ${platform} payload for ${name}\n`,
    });
  }
  for (const entry of extraRelease) {
    writeFixtureFile(root, "release", entry, (name) => `unrelated release payload for ${name}\n`);
  }
  const newer = new Date(Date.now() + 60 * 60 * 1000);
  for (const entry of extraBuild) {
    const value = typeof entry === "string" ? { name: entry, mtime: newer } : entry;
    writeFixtureFile(root, "build", value, (name) => `stale build payload for ${name}\n`);
  }
  fs.writeFileSync(path.join(bin, "gh"), FAKE_GH, { mode: 0o755 });
  fs.writeFileSync(path.join(bin, "gpg"), FAKE_GPG, { mode: 0o755 });
  const statePath = path.join(base, "gh-state.json");
  fs.writeFileSync(statePath, JSON.stringify({ releases, calls: [] }));
  return { platform, root, bin, statePath, gpgLog: path.join(base, "gpg-log.jsonl") };
}

function runSigner(fx, { args = [], platform = fx.platform } = {}) {
  const result = spawnSync(process.execPath, [path.join(fx.root, "scripts", "gpg-sign.js"), ...args], {
    cwd: fx.root,
    encoding: "utf8",
    env: {
      ...process.env,
      PATH: fx.bin + path.delimiter + process.env.PATH,
      FAKE_GH_STATE: fx.statePath,
      FAKE_GPG_LOG: fx.gpgLog,
      DACX_SIGN_PLATFORM: platform,
      GPG_KEY_ID: "E2E-TEST-KEY",
      GPG_PASSPHRASE: "e2e-passphrase",
      DACX_UPDATE_PRIVATE_KEY_PKCS8_BASE64: PRIVATE_KEY_B64,
    },
  });
  const state = JSON.parse(fs.readFileSync(fx.statePath, "utf8"));
  const signed = fs.existsSync(fx.gpgLog)
    ? fs.readFileSync(fx.gpgLog, "utf8").trim().split("\n").filter(Boolean).map((l) => JSON.parse(l).input)
    : [];
  return {
    status: result.status,
    stdout: result.stdout,
    stderr: result.stderr,
    calls: state.calls,
    posts: state.calls.filter((c) => c.method === "POST"),
    uploads: state.calls.filter((c) => c.upload).map((c) => c.upload),
    signed,
  };
}

function record(name, expected, result, evidence = {}) {
  scenarios.push({
    name,
    expected,
    status: result.status,
    posts: result.posts.length,
    uploads: [...result.uploads].sort(),
    signed: [...result.signed].sort(),
    stderr: result.stderr.replace(/e2e-passphrase/g, "[REDACTED]").slice(0, 400),
    ...evidence,
  });
}

function readChecksumEntries(fx, platform) {
  const checksumPath = path.join(fx.root, "release", CHECKSUM_FOR_PLATFORM[platform]);
  if (!fs.existsSync(checksumPath)) return {};
  const entries = {};
  for (const line of fs.readFileSync(checksumPath, "utf8").trim().split("\n")) {
    const match = line.match(/^([0-9a-f]{64}) {2}(.+)$/);
    if (match) entries[match[2]] = match[1];
  }
  return entries;
}

function assertChecksumsMatchRelease(fx, platform) {
  const entries = readChecksumEntries(fx, platform);
  const assets = PLATFORM_PROOF_ASSETS[platform];
  assert.deepEqual(Object.keys(entries).sort(), [...assets].sort());
  for (const name of assets) {
    const digest = crypto
      .createHash("sha256")
      .update(fs.readFileSync(path.join(fx.root, "release", name)))
      .digest("hex");
    assert.equal(entries[name], digest, `${name} checksum must hash the selected release payload`);
  }
  return entries;
}

const draft = (id, tag = TAG) => ({ id, tag_name: tag, name: `Dacx ${VERSION}`, draft: true, assets: [] });
const published = (id, tag = TAG) => ({ id, tag_name: tag, name: `Dacx ${VERSION}`, draft: false, assets: [] });

after(() => {
  fs.rmSync(workspace, { recursive: true, force: true });
  if (scenarios.length === 0) return;
  fs.mkdirSync(evidenceRoot, { recursive: true });
  const serialized = `${JSON.stringify({ schema: "dacx.gpg-sign.e2e.v1", scenarios }, null, 2)}\n`;
  fs.writeFileSync(path.join(evidenceRoot, "report.json"), serialized);
  const digest = crypto.createHash("sha256").update(serialized).digest("hex");
  fs.writeFileSync(path.join(evidenceRoot, "report.sha256"), `${digest}  report.json\n`);
});

test("mode 1: no draft for the tag fails, names ensure-draft-release, and creates nothing", { skip }, () => {
  const fx = makeFixture();
  const result = runSigner(fx);
  record("1-no-draft-refused", "non-zero exit, no POST, no upload", result);
  assert.notEqual(result.status, 0, result.stdout);
  assert.match(result.stderr, /scripts\/ensure-draft-release\.cjs/);
  assert.equal(result.posts.length, 0);
  assert.equal(result.uploads.length, 0);
});

test("mode 2: a draft on page 2 of the listing is found and used", { skip }, () => {
  const fillers = Array.from({ length: 100 }, (_, i) => published(i + 1, `v0.0.${i}`));
  const fx = makeFixture({ releases: [...fillers, draft(101)] });
  const result = runSigner(fx);
  record("2-draft-on-page-2", "exit 0, no POST, page 2 read, linux assets uploaded", result);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.posts.length, 0);
  assert.ok(result.calls.some((c) => c.endpoint.includes("page=2")), "page 2 must be read");
  assert.ok(result.uploads.includes(PLATFORM_PROOF_ASSETS.linux[0]));
});

test("mode 3: a published release for the tag is refused without --allow-published", { skip }, () => {
  const fx = makeFixture({ releases: [published(1)] });
  const result = runSigner(fx);
  record("3-published-refused", "non-zero exit naming --allow-published, no upload", result);
  assert.notEqual(result.status, 0, result.stdout);
  assert.match(result.stderr, /--allow-published/);
  assert.equal(result.uploads.length, 0);
  assert.equal(result.posts.length, 0);
});

test("mode 3: the published release is used only with --allow-published", { skip }, () => {
  const fx = makeFixture({ releases: [published(1)] });
  const result = runSigner(fx, { args: ["--allow-published"] });
  record("3-published-allowed", "exit 0 with flag, no POST", result);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.posts.length, 0);
  assert.ok(result.uploads.includes(PLATFORM_PROOF_ASSETS.linux[0]));
});

test("mode 4: a stray archive under build/ or release/ is ignored, never signed or uploaded", { skip }, () => {
  const fx = makeFixture({ releases: [draft(1)], extraRelease: ["old.zip"], extraBuild: ["old.zip"] });
  const result = runSigner(fx);
  record("4-stray-archive-ignored", "exit 0, old.zip ignored, not signed or uploaded", result);
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /old\.zip.*ignored/);
  assert.equal(result.signed.includes("old.zip"), false);
  assert.equal(result.uploads.includes("old.zip"), false);
});

test("mode 5: a missing asset of the current platform fails loudly (linux)", { skip }, () => {
  const fx = makeFixture({ releases: [draft(1)], omitRelease: ["Dacx-Linux-x86_64.flatpak"] });
  const result = runSigner(fx);
  record("5-missing-linux-asset-refused", "non-zero exit naming the asset, no upload", result);
  assert.notEqual(result.status, 0, result.stdout);
  assert.match(result.stderr, /Dacx-Linux-x86_64\.flatpak/);
  assert.equal(result.uploads.length, 0);
});

test("mode 5: a missing asset of the current platform fails loudly (macos)", { skip }, () => {
  const fx = makeFixture({ platform: "macos", releases: [draft(1)], omitRelease: ["Dacx-macOS.zip"] });
  const result = runSigner(fx);
  record("5-missing-macos-asset-refused", "non-zero exit naming the asset, no upload", result);
  assert.notEqual(result.status, 0, result.stdout);
  assert.match(result.stderr, /Dacx-macOS\.zip/);
  assert.equal(result.uploads.length, 0);
});

test("mode 6: another platform's primary assets in release/ stay untouched, never signed or uploaded", { skip }, () => {
  const fx = makeFixture({
    releases: [draft(1)],
    extraRelease: ["Dacx-Windows-x64.msi", "Dacx-macOS.dmg"],
  });
  const result = runSigner(fx);
  record("6-other-platform-ignored", "exit 0, msi and dmg listed as ignored and preserved, not signed or uploaded", result);
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /Dacx-Windows-x64\.msi.*ignored/);
  assert.match(result.stdout, /Dacx-macOS\.dmg.*ignored/);
  for (const name of ["Dacx-Windows-x64.msi", "Dacx-macOS.dmg"]) {
    assert.equal(result.signed.includes(name), false, `${name} must not be signed`);
    assert.equal(result.uploads.includes(name), false, `${name} must not be uploaded`);
    assert.equal(
      fs.readFileSync(path.join(fx.root, "release", name), "utf8"),
      `unrelated release payload for ${name}\n`,
      `${name} must be preserved`,
    );
  }
  assert.equal(result.uploads.some((n) => n.startsWith("Dacx-update-manifest")), false);
});

test("mode 7: an unknown DACX_SIGN_PLATFORM fails before any GitHub or gpg call", { skip }, () => {
  const fx = makeFixture({ releases: [draft(1)] });
  const result = runSigner(fx, { platform: "solaris" });
  record("7-unknown-platform-refused", "non-zero exit naming DACX_SIGN_PLATFORM, no GitHub or gpg call", result);
  assert.notEqual(result.status, 0, result.stdout);
  assert.match(result.stderr, /DACX_SIGN_PLATFORM/);
  assert.equal(result.calls.length, 0);
  assert.equal(result.signed.length, 0);
});

for (const [platform, asset] of [
  ["windows", "Something-2.0.0.msi"],
  ["macos", "Something-2.0.0.dmg"],
]) {
  test(`mode 8 (${platform}): an unrelated newer installer is ignored, never renamed, signed or uploaded`, { skip }, () => {
    const bytes = `unrelated newer ${platform} payload\n`;
    const mtime = new Date(Date.now() + 24 * 60 * 60 * 1000);
    const fx = makeFixture({
      platform,
      releases: [draft(1)],
      extraRelease: [{ name: asset, bytes, mtime }],
    });
    const result = runSigner(fx);
    record(
      `8-unrelated-newer-${platform}-ignored`,
      "exit 0, unrelated file preserved, only canonical assets signed and uploaded",
      result,
      { unrelatedAsset: asset },
    );
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.signed.includes(asset), false, `${asset} must not be signed`);
    assert.equal(result.uploads.includes(asset), false, `${asset} must not be uploaded`);
    assert.equal(
      fs.readFileSync(path.join(fx.root, "release", asset), "utf8"),
      bytes,
      `${asset} must stay in place with its bytes`,
    );
    for (const name of PLATFORM_PROOF_ASSETS[platform]) {
      assert.ok(result.signed.includes(name), `${name} must be signed`);
      assert.ok(result.uploads.includes(name), `${name} must be uploaded`);
      assert.equal(
        fs.readFileSync(path.join(fx.root, "release", name), "utf8"),
        `canonical ${platform} payload for ${name}\n`,
        `${name} must keep the canonical payload`,
      );
    }
    assertChecksumsMatchRelease(fx, platform);
  });
}

const ARBITRARY_BY_PLATFORM = {
  windows: "Something-1.0.0.msi",
  macos: "Something-1.0.0.dmg",
  linux: "Something-1.0.0.AppImage",
};

for (const platform of ["windows", "macos", "linux"]) {
  test(`mode 9 (${platform}): arbitrary same-extension files cannot replace a missing canonical asset`, { skip }, () => {
    const missing = PLATFORM_PROOF_ASSETS[platform][0];
    const fx = makeFixture({
      platform,
      releases: [draft(1)],
      omitRelease: [missing],
      extraRelease: [ARBITRARY_BY_PLATFORM[platform]],
      extraBuild: [missing],
    });
    const result = runSigner(fx);
    record(
      `9-missing-canonical-${platform}-refused`,
      "non-zero exit naming the canonical asset, no upload or signature",
      result,
      { missingAsset: missing },
    );
    assert.notEqual(result.status, 0, result.stdout);
    assert.ok(result.stderr.includes(missing), result.stderr);
    assert.equal(result.uploads.length, 0);
    assert.equal(result.signed.length, 0);
  });
}

for (const platform of ["windows", "macos", "linux"]) {
  test(`mode 10/11 (${platform}): canonical release payload wins over newer build/ duplicates and checksums hash it`, { skip }, () => {
    const fx = makeFixture({
      platform,
      releases: [draft(1)],
      extraBuild: [...PLATFORM_PROOF_ASSETS[platform]],
    });
    const result = runSigner(fx);
    const checksums = readChecksumEntries(fx, platform);
    record(
      `10-canonical-beats-build-${platform}`,
      "exit 0, canonical release payload signed and uploaded, checksums hash that payload",
      result,
      { checksums },
    );
    assert.equal(result.status, 0, result.stderr);
    for (const name of PLATFORM_PROOF_ASSETS[platform]) {
      assert.ok(result.signed.includes(name), `${name} must be signed`);
      assert.ok(result.uploads.includes(name), `${name} must be uploaded`);
      assert.equal(
        fs.readFileSync(path.join(fx.root, "release", name), "utf8"),
        `canonical ${platform} payload for ${name}\n`,
        `${name} must keep the canonical release payload`,
      );
    }
    assertChecksumsMatchRelease(fx, platform);
  });
}

for (const platform of ["windows", "macos", "linux"]) {
  test(`happy path (${platform}): a draft on page 1 signs and uploads exactly this platform's set`, { skip }, () => {
    const fx = makeFixture({ platform, releases: [draft(1)] });
    const result = runSigner(fx);
    record(`0-happy-path-${platform}`, "exit 0, this platform's assets, checksums and any manifest uploaded", result);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.posts.length, 0);
    const assets = PLATFORM_PROOF_ASSETS[platform];
    const checksum = CHECKSUM_FOR_PLATFORM[platform];
    const expectedUploads = [
      ...assets,
      ...assets.map((n) => `${n}.asc`),
      checksum,
      `${checksum}.asc`,
      ...(platform === "windows" ? WINDOWS_MANIFEST : []),
    ];
    assert.deepEqual([...result.uploads].sort(), [...expectedUploads].sort());
    assert.deepEqual([...result.signed].sort(), [...assets, checksum].sort());
    assertChecksumsMatchRelease(fx, platform);
  });
}
