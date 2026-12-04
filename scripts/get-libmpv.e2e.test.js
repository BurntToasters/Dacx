import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { after, test } from "node:test";
import { fileURLToPath } from "node:url";
import {
  DEFAULT_TARGETS,
  buildChecksumsManifest,
  checksumsPath,
  defaultTargetsForPlatform,
  loadChecksums,
  main,
  parseArgs,
  parseSevenZipListing,
  resolveLibmpvFiles,
  sevenZipCandidates,
  sevenZipInstallHint,
} from "./get-libmpv.js";

const repoRoot = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const evidenceRoot = path.join(repoRoot, "test-results", "e2e", "libmpv");
const evidenceInstall = path.join(evidenceRoot, "install-root");
const results = [];
const expectedTargets = [
  "macos-arm64",
  "macos-x64",
  "linux-arm64",
  "linux-x64",
  "win-arm64",
  "win-x64",
];
const commit = "a".repeat(40);

function sha256(data) {
  return crypto.createHash("sha256").update(data).digest("hex");
}

function targetFiles(target) {
  const osName = target.split("-")[0];
  const library = {
    macos: "libmpv.2.dylib",
    linux: "libmpv.so.2",
    win: "libmpv-2.dll",
  }[osName];
  const files = {
    [library]: `fixture library ${target}`,
    "include/mpv/client.h": `fixture client header ${target}`,
    "include/mpv/render.h": `fixture render header ${target}`,
    "include/mpv/render_gl.h": `fixture render_gl header ${target}`,
    "include/mpv/render_d3d11.h": `fixture render_d3d11 header ${target}`,
    "include/mpv/stream_cb.h": `fixture stream_cb header ${target}`,
    "DISTRIBUTION.md": `fixture distribution notice ${target}\n`,
    "COPYING.LGPLv2.1": `fixture LGPL notice ${target}\n`,
    Copyright: `fixture copyright notice ${target}\n`,
    "THIRD-PARTY-NOTICES.txt": `fixture third-party notices ${target}\n`,
  };
  if (osName === "win") files["libmpv.dll.a"] = `fixture import library ${target}`;
  return Object.fromEntries(Object.entries(files).map(([name, value]) => [name, Buffer.from(value)]));
}

// Read the builder's actual publication packageInputs() when its sibling
// checkout is available; the fallback keeps this app's tests self-contained.
// scripts/cli.js packOne() adds the final three legal files to those inputs.
function packageInputs(target) {
  const osName = target.split("-")[0];
  const builderRoot = path.resolve(repoRoot, "..", "ffmpeg_osx-builder");
  const publicationPath = path.join(builderRoot, "scripts", "lib", "publication.js");
  let inputs;
  if (fs.existsSync(publicationPath)) {
    const result = spawnSync(process.execPath, [
      "-e",
      "const { packageInputs } = require(process.env.DACX_BUILDER_PUBLICATION); process.stdout.write(JSON.stringify(packageInputs(process.argv[1])));",
      osName,
    ], {
      cwd: builderRoot,
      encoding: "utf8",
      env: { ...process.env, DBUILD_PRODUCT: "libmpv", DACX_BUILDER_PUBLICATION: publicationPath },
    });
    assert.equal(result.status, 0, result.stderr || "builder packageInputs() fixture failed");
    inputs = JSON.parse(result.stdout);
  } else {
    const library = { macos: "libmpv.2.dylib", linux: "libmpv.so.2", win: "libmpv-2.dll" }[osName];
    inputs = [
      library,
      "include/mpv/client.h",
      "include/mpv/render.h",
      "include/mpv/render_gl.h",
      "include/mpv/render_d3d11.h",
      "include/mpv/stream_cb.h",
    ];
    if (osName === "win") inputs.push("libmpv.dll.a");
    inputs.push("THIRD-PARTY-NOTICES.txt");
  }
  return [...inputs, "DISTRIBUTION.md", "COPYING.LGPLv2.1", "Copyright"];
}

function createRealArchive(target) {
  const candidates = process.platform === "win32"
    ? ["7z.exe", "7zz.exe", "7za.exe", "7z", "7zz", "7za"]
    : ["7zz", "7z", "7za"];
  const executable = candidates.find((candidate) => {
    const result = spawnSync(candidate, ["--help"], { encoding: "utf8", windowsHide: true });
    return !result.error && (result.status === 0 || result.status === 1);
  });
  assert.ok(executable, "real 7z E2E requires 7zz, 7z, or 7za");

  const workspace = fs.mkdtempSync(path.join(os.tmpdir(), "dacx-libmpv-real-7z-"));
  const payloadDir = path.join(workspace, "payload");
  fs.mkdirSync(payloadDir);
  const payload = targetFiles(target);
  const names = packageInputs(target);
  assert.deepEqual([...Object.keys(payload)].sort(), [...names].sort(), "fixture paths must match builder package inputs");
  for (const name of names) {
    const destination = path.join(payloadDir, ...name.split("/"));
    fs.mkdirSync(path.dirname(destination), { recursive: true });
    fs.writeFileSync(destination, payload[name]);
  }
  const [osName, arch] = target.split("-");
  const archivePath = path.join(workspace, `libmpv_${osName === "macos" ? "macOS" : osName}_${arch}.7z`);
  const result = spawnSync(executable, [
    "a", "-t7z", "-mx=9", archivePath,
    ...names.map((name) => name.split("/").join(path.sep)),
  ], { cwd: payloadDir, encoding: "utf8", windowsHide: true, timeout: 60_000 });
  assert.equal(result.status, 0, result.stderr || result.stdout || "7z fixture creation failed");
  return { bytes: fs.readFileSync(archivePath), workspace, payload };
}

function archiveFor(target) {
  const payload = Object.fromEntries(
    Object.entries(targetFiles(target)).map(([name, bytes]) => [name, bytes.toString("base64")]),
  );
  return Buffer.from(JSON.stringify({ files: payload }));
}

function makeReport(overrides = {}) {
  const targets = {};
  for (const target of expectedTargets) {
    const [osName, arch] = target.split("-");
    const filename = `libmpv_${osName === "macos" ? "macOS" : osName}_${arch}.7z`;
    targets[target] = {
      target,
      status: "success",
      duration_ms: 1,
      smoke: "passed",
      archive: `dist/${filename}`,
      expected_archive: `dist/${filename}`,
      sha256: sha256(archiveFor(target)),
    };
  }
  return {
    commit,
    version: "9.0.2",
    started_at: "2026-01-01T00:00:00.000Z",
    finished_at: "2026-01-01T00:00:01.000Z",
    success: true,
    targets,
    ...overrides,
  };
}

function reportUrlFor(version) {
  return `https://github.com/BurntToasters/ffmpeg_osx-builder/releases/download/libmpv-${version}/libmpv-report.json`;
}

function fixtureManifest(pin, report) {
  const targets = {};
  for (const target of expectedTargets) {
    const listed = report?.targets?.[target]?.sha256;
    targets[target] = {
      archiveSha256: /^[a-f0-9]{64}$/.test(listed || "") ? listed : sha256(archiveFor(target)),
      files: Object.fromEntries(Object.entries(targetFiles(target)).map(([name, bytes]) => [name, sha256(bytes)])),
    };
  }
  return buildChecksumsManifest({ pin, commit, targets });
}

function makeFixture({ rootDir = fs.mkdtempSync(path.join(os.tmpdir(), "dacx-libmpv-root-")), report, pinDigest, manifest = "auto", assetOverrides = {}, extraReports = {}, listOverride, extractOverride } = {}) {
  const effectiveReport = report ?? makeReport();
  const reportBytes = Buffer.from(JSON.stringify(effectiveReport));
  const reportUrl = reportUrlFor("9.0.2");
  const pin = {
    version: "9.0.2",
    release_tag: "libmpv-9.0.2",
    report_url: reportUrl,
    report_sha256: pinDigest ?? sha256(reportBytes),
  };
  fs.writeFileSync(path.join(rootDir, ".libmpv"), `${JSON.stringify(pin, null, 2)}\n`);
  fs.mkdirSync(path.dirname(checksumsPath(rootDir)), { recursive: true });
  if (manifest === "auto") {
    fs.writeFileSync(checksumsPath(rootDir), `${JSON.stringify(fixtureManifest(pin, effectiveReport), null, 2)}\n`);
  } else if (manifest) {
    fs.writeFileSync(checksumsPath(rootDir), `${JSON.stringify(manifest(fixtureManifest(pin, effectiveReport)), null, 2)}\n`);
  }
  const requests = [];
  const archiveTools = {
    list: async (archivePath) => {
      const bytes = fs.readFileSync(archivePath);
      const parsed = JSON.parse(bytes.toString("utf8"));
      if (listOverride) return listOverride(parsed);
      return Object.keys(parsed.files).map((entry) => ({ path: entry, type: "file" }));
    },
    extract: async (archivePath, destination) => {
      const bytes = fs.readFileSync(archivePath);
      if (extractOverride) return extractOverride(bytes, destination);
      const parsed = JSON.parse(bytes.toString("utf8"));
      for (const [relative, encoded] of Object.entries(parsed.files)) {
        const filePath = path.join(destination, ...relative.split("/"));
        fs.mkdirSync(path.dirname(filePath), { recursive: true });
        fs.writeFileSync(filePath, Buffer.from(encoded, "base64"));
      }
    },
  };
  const fetchImpl = async (url) => {
    requests.push(String(url));
    if (String(url) === reportUrl) return response(reportBytes);
    if (extraReports[String(url)]) return response(extraReports[String(url)]);
    const filename = path.posix.basename(new URL(String(url)).pathname);
    const target = expectedTargets.find((candidate) => {
      const [osName, arch] = candidate.split("-");
      return filename === `libmpv_${osName === "macos" ? "macOS" : osName}_${arch}.7z`;
    });
    assert.ok(target, `unexpected fixture request ${url}`);
    return response(assetOverrides[target] ?? archiveFor(target));
  };
  return {
    rootDir,
    reportBytes,
    reportUrl,
    requests,
    archiveTools,
    fetchImpl,
    runtime: { rootDir, fetchImpl, archiveTools, stdout: () => {}, stderr: () => {} },
  };
}

const noNetwork = async () => { throw new Error("network access attempted"); };
const noArchiveTools = {
  list: async () => { throw new Error("7-Zip listing attempted"); },
  extract: async () => { throw new Error("7-Zip extraction attempted"); },
};

function leftovers(rootDir) {
  const found = [];
  const walk = (directory) => {
    for (const entry of fs.readdirSync(directory, { withFileTypes: true })) {
      if (/^\.(stage|old)-|\.tmp-|\.download-/.test(entry.name)) found.push(entry.name);
      else if (entry.isDirectory()) walk(path.join(directory, entry.name));
    }
  };
  walk(path.join(rootDir, "resources", "libmpv"));
  return found;
}

function response(bytes, { status = 200, ok = true } = {}) {
  return {
    status,
    ok,
    url: "https://github.com/BurntToasters/ffmpeg_osx-builder/releases/download/libmpv-9.0.2/fixture",
    headers: { get: () => String(bytes.length) },
    arrayBuffer: async () => Uint8Array.from(bytes).buffer,
  };
}

async function records(name, operation) {
  try {
    const value = await operation();
    results.push({ name, status: "passed" });
    return value;
  } catch (error) {
    results.push({ name, status: "failed", error: error.message });
    throw error;
  }
}

test("default targets, --all, and explicit target overrides are exact", async () => {
  await records("default and override targets", async () => {
    assert.deepEqual(defaultTargetsForPlatform("darwin"), ["macos-arm64", "macos-x64"]);
    assert.deepEqual(defaultTargetsForPlatform("win32"), ["win-x64"]);
    assert.deepEqual(defaultTargetsForPlatform("linux"), ["linux-x64"]);
    const expectedCurrent = {
      darwin: ["macos-arm64", "macos-x64"],
      win32: ["win-x64"],
      linux: ["linux-x64"],
    }[process.platform];
    assert.ok(expectedCurrent, `unsupported test host ${process.platform}`);
    assert.deepEqual(DEFAULT_TARGETS, expectedCurrent);
    assert.deepEqual(parseArgs([]).targets, expectedCurrent);
    assert.deepEqual(parseArgs(["--missing-only"]).targets, expectedCurrent);
    assert.deepEqual(parseArgs([], "win32").targets, ["win-x64"]);
    assert.deepEqual(parseArgs([], "linux").targets, ["linux-x64"]);
    assert.deepEqual(parseArgs(["--all"]).targets, expectedTargets);
    assert.equal(parseArgs(["--check"]).offline, true);
    assert.deepEqual(parseArgs(["--target", "macos-arm64", "--target", "win-x64", "--target", "macos-arm64"]).targets,
      ["macos-arm64", "win-x64"]);
    assert.throws(() => parseArgs(["--target", "bsd-x64"]), /unsupported target/i);
    assert.throws(() => parseArgs(["--target"]), /requires a target/i);
    assert.throws(() => parseArgs(["--version", "9.0.3"]), /only valid with --update/i);
    assert.throws(() => parseArgs(["--force", "--check"]), /cannot be combined/i);
  });
});

test("7-Zip is found in default install locations that are not on PATH", async () => {
  await records("7-Zip default locations", async () => {
    const windows = sevenZipCandidates("win32", {
      ProgramFiles: "C:\\Program Files",
      "ProgramFiles(x86)": "C:\\Program Files (x86)",
    });
    assert.ok(windows.indexOf("7z.exe") < windows.indexOf("C:\\Program Files\\7-Zip\\7z.exe"));
    assert.ok(windows.includes("C:\\Program Files (x86)\\7-Zip\\7z.exe"));
    assert.ok(sevenZipCandidates("darwin", {}).includes("/opt/homebrew/bin/7zz"));
    assert.deepEqual(sevenZipCandidates("linux", {}), ["7zz", "7z", "7za"]);
    assert.match(sevenZipInstallHint("win32"), /winget install/);
    assert.match(sevenZipInstallHint("darwin"), /brew install sevenzip/);
  });
});

test("help exits before pin loading or network access", async () => {
  await records("help has no side effects", async () => {
    const fixture = makeFixture();
    fs.rmSync(path.join(fixture.rootDir, ".libmpv"));
    let fetchCalls = 0;
    const result = await main(["--help"], {
      rootDir: fixture.rootDir,
      fetchImpl: async () => { fetchCalls += 1; throw new Error("network must not run"); },
      stdout: () => {},
      stderr: () => {},
    });
    assert.equal(result.status, "help");
    assert.equal(fetchCalls, 0);
  });
});

test("production pin and tracked checksums agree, and a pending digest fails closed in an isolated fixture", async () => {
  await records("production pin and manifest", async () => {
    const pin = JSON.parse(fs.readFileSync(path.join(repoRoot, ".libmpv"), "utf8"));
    assert.equal(pin.release_tag, `libmpv-${pin.version}`);
    assert.equal(pin.report_url, reportUrlFor(pin.version));
    assert.ok(pin.report_sha256 === "PENDING_PUBLICATION" || /^[a-f0-9]{64}$/.test(pin.report_sha256));
    if (pin.report_sha256 !== "PENDING_PUBLICATION") {
      const manifest = loadChecksums(repoRoot, {
        version: pin.version,
        releaseTag: pin.release_tag,
        reportSha256: pin.report_sha256,
      });
      assert.ok(manifest, "resources/libmpv/checksums.json must be tracked beside the pin");
      assert.deepEqual(Object.keys(manifest.targets).sort(), [...expectedTargets].sort());
    }
    const ignored = spawnSync("git", ["check-ignore", "-q", "resources/libmpv/macos/arm64/files/libmpv.2.dylib"], { cwd: repoRoot });
    assert.equal(ignored.status, 0, "installed libmpv binaries must be gitignored");
    const tracked = spawnSync("git", ["check-ignore", "-q", "resources/libmpv/checksums.json"], { cwd: repoRoot });
    assert.equal(tracked.status, 1, "checksums.json must not be gitignored");

    const fixture = makeFixture({ pinDigest: "PENDING_PUBLICATION" });
    await assert.rejects(
      main(["--target", "win-x64"], fixture.runtime),
      /report sha-256 is pending/i,
    );
    assert.equal(fixture.requests.length, 0);
  });
});

test("verified download installs in-repo, and a current install needs no network or 7-Zip", async () => {
  await records("download, install, and offline reuse", async () => {
    const fixture = makeFixture();
    const result = await main(["--target", "win-x64"], fixture.runtime);
    assert.equal(result.status, "ok");
    assert.deepEqual(result.targets.map((item) => item.target), ["win-x64"]);
    const verified = result.targets[0];
    assert.equal(verified.status, "installed");
    assert.equal(verified.directory, path.join(fixture.rootDir, "resources", "libmpv", "win", "x64", "files"));
    assert.equal(fs.readFileSync(verified.libraryPath, "utf8"), "fixture library win-x64");
    assert.match(fs.readFileSync(verified.noticePath, "utf8"), /fixture third-party notices/);
    for (const noticePath of verified.noticePaths) assert.equal(fs.existsSync(noticePath), true);
    assert.equal(sha256(fs.readFileSync(verified.sourceReportPath)), sha256(fixture.reportBytes));
    const receipt = JSON.parse(fs.readFileSync(verified.receiptPath, "utf8"));
    assert.equal(receipt.version, "9.0.2");
    assert.equal(receipt.commit, commit);
    assert.equal(receipt.target, "win-x64");
    assert.equal(receipt.archive_sha256, sha256(archiveFor("win-x64")));
    assert.equal(receipt.report_sha256, sha256(fixture.reportBytes));
    assert.equal(fs.existsSync(verified.importLibraryPath), true);
    assert.equal(fixture.requests.length, 2);
    assert.deepEqual(leftovers(fixture.rootDir), []);

    const reused = await resolveLibmpvFiles("win-x64", {
      rootDir: fixture.rootDir,
      fetchImpl: noNetwork,
      archiveTools: noArchiveTools,
    });
    assert.equal(reused.status, "current");
    assert.equal(reused.libraryPath, verified.libraryPath);

    const checked = await main(["--check", "--target", "win-x64"], {
      ...fixture.runtime,
      fetchImpl: noNetwork,
      archiveTools: noArchiveTools,
    });
    assert.equal(checked.targets[0].status, "current");
    assert.equal(fixture.requests.length, 2);

    const forced = await main(["--force", "--target", "win-x64"], fixture.runtime);
    assert.equal(forced.targets[0].status, "installed");
    assert.equal(fixture.requests.length, 4);
    assert.deepEqual(leftovers(fixture.rootDir), []);
  });
});

test("real 7z builder payload uses production listing and extraction", async () => {
  await records("real 7z production adapter", async () => {
    const windowsListing = parseSevenZipListing(
      "Path = include\\mpv\nAttributes = D\n\nPath = include\\mpv\\client.h\nAttributes = A\n",
      "win32",
    );
    assert.deepEqual(windowsListing, [
      { path: "include/mpv", type: "directory" },
      { path: "include/mpv/client.h", type: "file" },
    ]);
    const posixDirectory = parseSevenZipListing("Path = include/mpv\nAttributes = D\n", "linux");
    assert.deepEqual(posixDirectory, [{ path: "include/mpv", type: "directory" }]);

    const target = "linux-x64";
    const realArchive = createRealArchive(target);
    assert.deepEqual(realArchive.bytes.subarray(0, 6), Buffer.from([0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c]));
    const report = makeReport();
    report.targets[target].sha256 = sha256(realArchive.bytes);
    const rootDir = path.join(evidenceRoot, "real-7z-root");
    fs.rmSync(rootDir, { recursive: true, force: true });
    fs.mkdirSync(rootDir, { recursive: true });
    const fixture = makeFixture({
      rootDir,
      report,
      assetOverrides: { [target]: realArchive.bytes },
    });
    try {
      const verified = await resolveLibmpvFiles(target, {
        rootDir: fixture.rootDir,
        fetchImpl: fixture.fetchImpl,
      });
      assert.equal(fs.readFileSync(verified.libraryPath, "utf8"), realArchive.payload["libmpv.so.2"].toString());
      assert.equal(fs.readFileSync(verified.headers.client, "utf8"), realArchive.payload["include/mpv/client.h"].toString());
      assert.equal(fs.existsSync(verified.noticePath), true);
      assert.equal(fs.existsSync(verified.sourceReportPath), true);
    } finally {
      fs.rmSync(realArchive.workspace, { recursive: true, force: true });
    }
  });
});

test("missing, damaged, stale, or incomplete checksums.json fails closed before any download", async () => {
  await records("manifest failures", async () => {
    const cases = [
      ["missing", null, /has no checksums for linux-x64/i],
      ["wrong schema", (manifest) => ({ ...manifest, schema: "other" }), /invalid resources\/libmpv\/checksums\.json/i],
      ["stale pin", (manifest) => ({ ...manifest, report_sha256: "1".repeat(64) }), /but \.libmpv pins/i],
      ["missing target", (manifest) => { const targets = { ...manifest.targets }; delete targets["linux-x64"]; return { ...manifest, targets }; }, /has no checksums for linux-x64/i],
      ["unknown target", (manifest) => ({ ...manifest, targets: { ...manifest.targets, "bsd-x64": manifest.targets["linux-x64"] } }), /unknown target/i],
      ["bad digest", (manifest) => ({ ...manifest, targets: { ...manifest.targets, "linux-x64": { ...manifest.targets["linux-x64"], files: { ...manifest.targets["linux-x64"].files, "libmpv.so.2": "bad" } } } }), /file checksums do not match/i],
      ["wrong path", (manifest) => ({ ...manifest, targets: { ...manifest.targets, "linux-x64": { ...manifest.targets["linux-x64"], path: "../outside" } } }), /entry is malformed/i],
    ];
    for (const [name, manifest, pattern] of cases) {
      const fixture = makeFixture({ manifest });
      await assert.rejects(main(["--target", "linux-x64"], fixture.runtime), pattern, name);
      assert.equal(fixture.requests.length, 0, `${name}: nothing may be requested`);
    }
    const unparseable = makeFixture();
    fs.writeFileSync(checksumsPath(unparseable.rootDir), "{");
    await assert.rejects(main(["--target", "linux-x64"], unparseable.runtime), /could not be parsed/i);
    assert.equal(unparseable.requests.length, 0);
  });
});

test("report digest mismatch fails before requesting an asset or extracting", async () => {
  await records("report digest mismatch", async () => {
    const fixture = makeFixture({ pinDigest: "0".repeat(64) });
    let extractionCalls = 0;
    fixture.archiveTools.extract = async () => { extractionCalls += 1; };
    await assert.rejects(main(["--target", "linux-x64"], fixture.runtime), /report sha-256 mismatch/i);
    assert.equal(fixture.requests.length, 1);
    assert.equal(extractionCalls, 0);
  });
});

test("release report schema, version, commit, target status, archive names, and hashes are fail-closed", async () => {
  await records("invalid release reports", async () => {
    const badReports = [
      ["version", (report) => ({ ...report, version: "9.0.3" })],
      ["commit", (report) => ({ ...report, commit: "not-a-commit" })],
      ["overall status", (report) => ({ ...report, success: false })],
      ["target status", (report) => ({ ...report, targets: { ...report.targets, "linux-x64": { ...report.targets["linux-x64"], status: "failed" } } })],
      ["smoke status", (report) => ({ ...report, targets: { ...report.targets, "linux-x64": { ...report.targets["linux-x64"], smoke: "failed" } } })],
      ["extra target", (report) => ({ ...report, targets: { ...report.targets, "freebsd-x64": { ...report.targets["linux-x64"], target: "freebsd-x64" } } })],
      ["missing target", (report) => { const targets = { ...report.targets }; delete targets["linux-x64"]; return { ...report, targets }; }],
      ["archive name", (report) => ({ ...report, targets: { ...report.targets, "linux-x64": { ...report.targets["linux-x64"], archive: "dist/evil.7z" } } })],
      ["archive digest", (report) => ({ ...report, targets: { ...report.targets, "linux-x64": { ...report.targets["linux-x64"], sha256: "bad" } } })],
    ];
    for (const [name, mutate] of badReports) {
      const fixture = makeFixture({ report: mutate(makeReport()) });
      await assert.rejects(main(["--target", "linux-x64"], fixture.runtime), /invalid libmpv release report/i, name);
      assert.equal(fixture.requests.length, 1, `${name}: asset must not be requested`);
    }
  });
});

test("archive and per-file digests are enforced and a failed refetch preserves the previous install", async () => {
  await records("archive digest, manifest digest, and install preservation", async () => {
    const good = makeFixture();
    const first = await resolveLibmpvFiles("linux-x64", good.runtime);
    const before = fs.readFileSync(first.libraryPath);

    const wrongArchive = makeFixture({
      rootDir: good.rootDir,
      assetOverrides: { "linux-x64": Buffer.from("not the report-pinned archive") },
    });
    let extractionCalls = 0;
    wrongArchive.archiveTools.extract = async () => { extractionCalls += 1; };
    await assert.rejects(resolveLibmpvFiles("linux-x64", { ...wrongArchive.runtime, force: true }), /archive sha-256 mismatch/i);
    assert.equal(extractionCalls, 0);
    assert.deepEqual(fs.readFileSync(first.libraryPath), before);
    assert.deepEqual(leftovers(good.rootDir), []);

    // The archive matches the report, but the report no longer matches the tracked manifest.
    const staleReport = makeReport();
    staleReport.targets["linux-x64"].sha256 = sha256(Buffer.from("replaced release asset"));
    const stale = makeFixture({
      rootDir: good.rootDir,
      report: staleReport,
      manifest: (manifest) => ({ ...manifest, targets: { ...manifest.targets, "linux-x64": { ...manifest.targets["linux-x64"], archive_sha256: sha256(archiveFor("linux-x64")) } } }),
    });
    fs.writeFileSync(first.libraryPath, "tampered library");
    await assert.rejects(resolveLibmpvFiles("linux-x64", stale.runtime), /checksums\.json is stale/i);
    assert.equal(stale.requests.length, 1);

    // The archive verifies, but one extracted file differs from the tracked manifest.
    const fileMismatch = makeFixture({
      manifest: (manifest) => ({ ...manifest, targets: { ...manifest.targets, "linux-x64": { ...manifest.targets["linux-x64"], files: { ...manifest.targets["linux-x64"].files, "libmpv.so.2": "2".repeat(64) } } } }),
    });
    await assert.rejects(resolveLibmpvFiles("linux-x64", fileMismatch.runtime), /sha-256 mismatch for linux-x64 libmpv\.so\.2[\s\S]*nothing was installed/i);
    assert.equal(fs.existsSync(path.join(fileMismatch.rootDir, "resources", "libmpv", "linux", "x64")), false);
    assert.deepEqual(leftovers(fileMismatch.rootDir), []);
  });
});

test("unsafe archive paths, links, special entries, duplicates, and missing files never extract", async () => {
  await records("unsafe archive rejection", async () => {
    const invalidListings = [
      [{ path: "../outside", type: "file" }],
      [{ path: "/absolute", type: "file" }],
      [{ path: "C:/outside", type: "file" }],
      [{ path: "libmpv.so.2", type: "symlink" }],
      [{ path: "include", type: "directory" }, { path: "include", type: "directory" }],
      [{ path: "include/../../outside", type: "file" }],
    ];
    for (const listing of invalidListings) {
      const fixture = makeFixture({ listOverride: () => listing });
      let extractionCalls = 0;
      fixture.archiveTools.extract = async () => { extractionCalls += 1; };
      await assert.rejects(resolveLibmpvFiles("linux-x64", fixture.runtime), /unsafe or unexpected archive/i);
      assert.equal(extractionCalls, 0);
      assert.deepEqual(leftovers(fixture.rootDir), []);
    }
    const incomplete = makeFixture({ listOverride: () => [{ path: "libmpv.so.2", type: "file" }] });
    let extractionCalls = 0;
    incomplete.archiveTools.extract = async () => { extractionCalls += 1; };
    await assert.rejects(resolveLibmpvFiles("linux-x64", incomplete.runtime), /missing required archive file/i);
    assert.equal(extractionCalls, 0);
  });
});

test("check mode fails on missing or modified installs without network, and online runs repair them", async () => {
  await records("check failures and online repair", async () => {
    const missing = makeFixture();
    await assert.rejects(
      resolveLibmpvFiles("macos-x64", { rootDir: missing.rootDir, offline: true, fetchImpl: noNetwork, archiveTools: noArchiveTools }),
      /is not installed under resources\/libmpv\/macos\/x64/i,
    );
    assert.equal(missing.requests.length, 0);

    const fixture = makeFixture();
    const good = await resolveLibmpvFiles("macos-x64", fixture.runtime);
    const tampering = [
      ["modified library", () => fs.writeFileSync(good.libraryPath, "tampered library")],
      ["extra file", () => fs.writeFileSync(path.join(good.directory, "extra.dylib"), "extra")],
      ["missing header", () => fs.rmSync(good.headers.client)],
      ["rewritten receipt", () => {
        fs.writeFileSync(good.libraryPath, "tampered library");
        const receipt = JSON.parse(fs.readFileSync(good.receiptPath, "utf8"));
        receipt.files["libmpv.2.dylib"] = sha256(Buffer.from("tampered library"));
        fs.writeFileSync(good.receiptPath, JSON.stringify(receipt));
      }],
      ["replaced report", () => fs.writeFileSync(good.sourceReportPath, "{}")],
    ];
    for (const [name, tamper] of tampering) {
      tamper();
      await assert.rejects(
        resolveLibmpvFiles("macos-x64", { rootDir: fixture.rootDir, offline: true, fetchImpl: noNetwork, archiveTools: noArchiveTools }),
        /installed libmpv integrity failure/i,
        name,
      );
      const repaired = await resolveLibmpvFiles("macos-x64", fixture.runtime);
      assert.equal(repaired.status, "installed", name);
      assert.equal(fs.readFileSync(repaired.libraryPath, "utf8"), "fixture library macos-x64", name);
      assert.equal(fs.existsSync(path.join(good.directory, "extra.dylib")), false, name);
      assert.deepEqual(leftovers(fixture.rootDir), []);
    }
  });
});

test("update regenerates checksums.json for the pinned release and installs all six targets", async () => {
  await records("update for the current pin", async () => {
    fs.rmSync(evidenceInstall, { recursive: true, force: true });
    fs.mkdirSync(evidenceInstall, { recursive: true });
    const fixture = makeFixture({ rootDir: evidenceInstall, manifest: null });
    const pinBefore = fs.readFileSync(path.join(fixture.rootDir, ".libmpv"), "utf8");
    const lines = [];
    const result = await main(["--update"], { ...fixture.runtime, stdout: (line) => lines.push(line) });
    assert.equal(result.status, "ok");
    assert.equal(fs.readFileSync(path.join(fixture.rootDir, ".libmpv"), "utf8"), pinBefore);
    const written = JSON.parse(fs.readFileSync(checksumsPath(fixture.rootDir), "utf8"));
    assert.deepEqual(written, fixtureManifest(JSON.parse(pinBefore), makeReport()));
    assert.equal(result.changes.length, 62);
    assert.ok(lines.some((line) => line.includes(sha256(Buffer.from("fixture library win-arm64")))), "the diff must print new file hashes");
    assert.ok(lines.some((line) => /matches \.libmpv/.test(line)));
    const checked = await main(["--check", "--all"], { ...fixture.runtime, fetchImpl: noNetwork, archiveTools: noArchiveTools });
    assert.deepEqual(checked.targets.map((item) => [item.target, item.status]), expectedTargets.map((target) => [target, "current"]));
    assert.deepEqual(leftovers(fixture.rootDir), []);

    const mismatched = makeFixture({ manifest: null, pinDigest: "0".repeat(64) });
    await assert.rejects(main(["--update"], mismatched.runtime), /report sha-256 mismatch/i);
    assert.equal(fs.existsSync(checksumsPath(mismatched.rootDir)), false);
  });
});

test("update to a new version rewrites the pin and manifest together, and any failure changes nothing", async () => {
  await records("update to a new version", async () => {
    const nextReport = makeReport({ version: "9.0.3", commit: "c".repeat(40) });
    const nextBytes = Buffer.from(JSON.stringify(nextReport));
    const extraReports = { [reportUrlFor("9.0.3")]: nextBytes };

    const failing = makeFixture({ extraReports, assetOverrides: { "win-x64": Buffer.from("corrupt archive") } });
    await main(["--all"], makeFixture({ rootDir: failing.rootDir }).runtime);
    const pinBefore = fs.readFileSync(path.join(failing.rootDir, ".libmpv"), "utf8");
    const manifestBefore = fs.readFileSync(checksumsPath(failing.rootDir), "utf8");
    await assert.rejects(main(["--update", "--version", "9.0.3"], failing.runtime), /archive sha-256 mismatch/i);
    assert.equal(fs.readFileSync(path.join(failing.rootDir, ".libmpv"), "utf8"), pinBefore);
    assert.equal(fs.readFileSync(checksumsPath(failing.rootDir), "utf8"), manifestBefore);
    await main(["--check", "--all"], { ...failing.runtime, fetchImpl: noNetwork, archiveTools: noArchiveTools });
    assert.deepEqual(leftovers(failing.rootDir), []);

    const wrongVersion = makeFixture({ extraReports: { [reportUrlFor("9.0.4")]: nextBytes } });
    await assert.rejects(main(["--update", "--version", "9.0.4"], wrongVersion.runtime), /invalid libmpv release report: version must be 9\.0\.4/i);

    const fixture = makeFixture({ extraReports });
    await main(["--target", "linux-x64"], fixture.runtime);
    const lines = [];
    const result = await main(["--update", "--version", "9.0.3"], { ...fixture.runtime, stdout: (line) => lines.push(line) });
    assert.equal(result.version, "9.0.3");
    assert.ok(lines.some((line) => line.includes(sha256(nextBytes)) && /NEW PIN/.test(line)), "a new report digest must be shown for cross-checking");
    assert.deepEqual(JSON.parse(fs.readFileSync(path.join(fixture.rootDir, ".libmpv"), "utf8")), {
      version: "9.0.3",
      release_tag: "libmpv-9.0.3",
      report_url: reportUrlFor("9.0.3"),
      report_sha256: sha256(nextBytes),
    });
    const manifest = JSON.parse(fs.readFileSync(checksumsPath(fixture.rootDir), "utf8"));
    assert.equal(manifest.version, "9.0.3");
    assert.equal(manifest.commit, "c".repeat(40));
    assert.equal(manifest.report_sha256, sha256(nextBytes));
    const checked = await main(["--check", "--all"], { ...fixture.runtime, fetchImpl: noNetwork, archiveTools: noArchiveTools });
    assert.equal(checked.version, "9.0.3");
    assert.equal(checked.targets.length, 6);
    assert.deepEqual(leftovers(fixture.rootDir), []);
  });
});

after(() => {
  fs.mkdirSync(evidenceRoot, { recursive: true });
  const report = {
    schema: "dacx.libmpv.e2e.v2",
    status: results.length > 0 && results.every((item) => item.status === "passed") ? "passed" : "failed",
    checks: results,
    target_ids: expectedTargets,
    install_root: path.relative(repoRoot, path.join(evidenceInstall, "resources", "libmpv")),
  };
  const serialized = `${JSON.stringify(report, null, 2)}\n`;
  fs.writeFileSync(path.join(evidenceRoot, "report.json"), serialized);
  fs.writeFileSync(path.join(evidenceRoot, "report.sha256"), `${sha256(serialized)}  report.json\n`);
});
