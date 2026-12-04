#!/usr/bin/env node
import assert from "node:assert/strict";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { assembleUniversalFramework, codeSignatureFreeSliceSha256 } from "./mac-libmpv-framework.js";
import { verifyAppBinaryPayload } from "./mac-libmpv-prepare.js";

const ROOT = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const EXPECTED_FILES = [
  "DISTRIBUTION.md",
  "COPYING.LGPLv2.1",
  "Copyright",
  "THIRD-PARTY-NOTICES.txt",
  "include/mpv/client.h",
  "include/mpv/render.h",
  "include/mpv/render_d3d11.h",
  "include/mpv/render_gl.h",
  "include/mpv/stream_cb.h",
  "libmpv.2.dylib",
];
const LEGAL_FILES = [
  "DISTRIBUTION.md",
  "COPYING.LGPLv2.1",
  "Copyright",
  "THIRD-PARTY-NOTICES.txt",
];
const SHARED_LEGAL_FILES = LEGAL_FILES.filter((name) => name !== "THIRD-PARTY-NOTICES.txt");

function sha256(value) {
  return crypto.createHash("sha256").update(value).digest("hex");
}

function run(command, args, options = {}) {
  const result = spawnSync(command, args, {
    cwd: options.cwd || ROOT,
    env: options.env || process.env,
    encoding: "utf8",
    maxBuffer: 16 * 1024 * 1024,
    stdio: ["ignore", "pipe", "pipe"],
  });
  if (result.error) throw new Error(`Could not run ${command}: ${result.error.message}`);
  if (result.status !== 0) {
    throw new Error(`${command} ${args.join(" ")} failed (${result.status}): ${result.stderr || result.stdout}`);
  }
  return result.stdout;
}

function runNativeSmoke(command, args) {
  const result = spawnSync(command, args, {
    cwd: ROOT,
    env: process.env,
    encoding: "utf8",
    maxBuffer: 16 * 1024 * 1024,
    stdio: ["ignore", "pipe", "pipe"],
  });
  if (result.error) throw new Error(`Could not run native libmpv smoke: ${result.error.message}`);
  if (result.status === 0) return { status: "passed", exitCode: 0 };
  throw new Error(`Native libmpv smoke failed (${result.status ?? result.signal}): ${result.stderr || result.stdout}`);
}

function findTool(names) {
  for (const name of names) {
    const result = spawnSync(name, ["--help"], { stdio: "ignore" });
    if (!result.error) return name;
  }
  throw new Error(`Required macOS assembly tool is missing: ${names.join(" or ")}`);
}

function archiveEntries(text, archivePath) {
  const entries = [];
  for (const block of text.split(/\r?\n\s*\r?\n/)) {
    const fields = {};
    for (const line of block.split(/\r?\n/)) {
      const split = line.indexOf(" = ");
      if (split >= 0) fields[line.slice(0, split)] = line.slice(split + 3);
    }
    const name = fields.Path;
    if (!name || path.resolve(name) === path.resolve(archivePath)) continue;
    const attributes = fields.Attributes || "";
    if (fields["Symbolic Link"] || fields["Hard Link"] || fields["Reparse Point"] || /\bL\b/.test(attributes)) {
      throw new Error(`Fixture archive contains a link: ${name}`);
    }
    entries.push({ name, type: fields.Folder === "+" || /\bD\b/.test(attributes) ? "directory" : "file" });
  }
  return entries;
}

function validateArchiveListing(listing, archivePath) {
  const entries = archiveEntries(listing, archivePath);
  const actualFiles = entries.filter((entry) => entry.type === "file").map((entry) => entry.name).sort();
  const actualDirectories = entries.filter((entry) => entry.type === "directory").map((entry) => entry.name).sort();
  assert.deepEqual(actualFiles, [...EXPECTED_FILES].sort(), `unexpected fixture archive files: ${archivePath}`);
  assert.equal(new Set(actualDirectories).size, actualDirectories.length, `duplicate fixture archive directory: ${archivePath}`);
  assert.ok(actualDirectories.every((name) => ["include", "include/mpv"].includes(name)),
    `unexpected fixture archive directory: ${archivePath}`);
}

function inspectTree(root) {
  const entries = [];
  function walk(directory, relative = "") {
    for (const entry of fs.readdirSync(directory, { withFileTypes: true })) {
      const name = relative ? `${relative}/${entry.name}` : entry.name;
      const absolute = path.join(directory, entry.name);
      const stat = fs.lstatSync(absolute);
      assert.equal(stat.isSymbolicLink(), false, `fixture extraction contains a link: ${name}`);
      if (stat.isDirectory()) {
        entries.push(`directory:${name}`);
        walk(absolute, name);
      } else {
        assert.equal(stat.isFile(), true, `fixture extraction contains a special file: ${name}`);
        assert.ok(stat.size > 0, `fixture extraction contains an empty file: ${name}`);
        entries.push(`file:${name}`);
      }
    }
  }
  walk(root);
  return entries.sort();
}

function treeDigest(root) {
  const rows = [];
  function walk(directory, relative = "") {
    for (const entry of fs.readdirSync(directory).sort()) {
      const name = relative ? `${relative}/${entry}` : entry;
      const absolute = path.join(directory, entry);
      const stat = fs.lstatSync(absolute);
      if (stat.isSymbolicLink()) {
        rows.push(`link\0${name}\0${fs.readlinkSync(absolute)}`);
      } else if (stat.isDirectory()) {
        rows.push(`directory\0${name}`);
        walk(absolute, name);
      } else {
        rows.push(`file\0${name}\0${sha256(fs.readFileSync(absolute))}`);
      }
    }
  }
  walk(root);
  return sha256(rows.join("\n"));
}

function makeHeaders(directory) {
  return Object.fromEntries(EXPECTED_FILES
    .filter((name) => name.startsWith("include/mpv/"))
    .map((name) => [path.basename(name, ".h"), path.join(directory, ...name.split("/"))]));
}

function makeFixtureResult({ target, directory, archivePath, reportPath, receiptPath, notices, reportSha256, version, commit }) {
  const libraryPath = path.join(directory, "libmpv.2.dylib");
  const archiveSha256 = sha256(fs.readFileSync(archivePath));
  return {
    target,
    directory,
    libraryPath,
    includeDir: path.join(directory, "include", "mpv"),
    headers: makeHeaders(directory),
    notices,
    noticePaths: Object.values(notices),
    version,
    commit,
    archiveSha256,
    reportSha256,
    sourceReportPath: reportPath,
    receiptPath,
  };
}

async function main() {
  assert.equal(process.platform, "darwin", "the native assembly E2E must run on macOS");
  assert.equal(process.arch, "arm64", "the universal smoke must run natively on Apple Silicon");
  assert.equal(spawnSync("arch", ["-x86_64", "/usr/bin/true"], { stdio: "ignore" }).status, 0,
    "Rosetta x86_64 execution is required for the universal smoke");
  const fixtureDir = process.env.DACX_LIBMPV_FIXTURE_DIR;
  assert.ok(fixtureDir, "set DACX_LIBMPV_FIXTURE_DIR to the libmpv builder's fixture-only dist directory");
  const fixtureRoot = path.resolve(fixtureDir);
  const builderReportPath = path.join(fixtureRoot, "libmpv-report.json");
  const builderReportStat = fs.lstatSync(builderReportPath, { throwIfNoEntry: false });
  assert.ok(builderReportStat?.isFile() && !builderReportStat.isSymbolicLink() && builderReportStat.size > 0,
    `missing builder report ${builderReportPath}`);
  const builderReportBytes = fs.readFileSync(builderReportPath);
  const builderReportSha256 = sha256(builderReportBytes);
  const builderReport = JSON.parse(builderReportBytes.toString("utf8"));
  assert.match(builderReport.version, /^\d+\.\d+\.\d+$/);
  assert.match(builderReport.commit, /^[a-f0-9]{40}$/);
  assert.equal(typeof builderReport.success, "boolean");
  const sevenZip = findTool(["7zz", "7z", "7za"]);
  const lipo = "/usr/bin/lipo";
  const otool = "/usr/bin/otool";
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "dacx-mac-libmpv-assembly-e2e-"));
  const compilerRoot = fs.mkdtempSync(path.join("/private/tmp", "dacx-mac-libmpv-compiler-"));
  const swiftModuleCache = path.join(compilerRoot, "swift-module-cache");
  fs.mkdirSync(swiftModuleCache);
  const evidenceRoot = path.join(ROOT, "test-results", "e2e", "mac-libmpv-assembly");
  fs.rmSync(evidenceRoot, { recursive: true, force: true });
  fs.mkdirSync(evidenceRoot, { recursive: true });

  try {
    const targetSpecs = [
      { target: "macos-arm64", arch: "arm64", archive: "libmpv_macOS_arm64.7z" },
      { target: "macos-x64", arch: "x86_64", archive: "libmpv_macOS_x64.7z" },
    ];
    const extracted = {};
    const inputRecords = {};
    for (const spec of targetSpecs) {
      const archivePath = path.join(fixtureRoot, spec.archive);
      const archiveStat = fs.lstatSync(archivePath, { throwIfNoEntry: false });
      assert.ok(archiveStat?.isFile() && !archiveStat.isSymbolicLink() && archiveStat.size > 0,
        `missing regular fixture archive ${archivePath}`);
      const listing = run(sevenZip, ["l", "-slt", archivePath]);
      validateArchiveListing(listing, archivePath);
      const directory = path.join(temporary, spec.target);
      fs.mkdirSync(directory);
      run(sevenZip, ["x", "-y", archivePath, `-o${directory}`]);
      const tree = inspectTree(directory);
      const expectedTree = [
        "directory:include",
        "directory:include/mpv",
        ...EXPECTED_FILES.map((name) => `file:${name}`),
      ].sort();
      assert.deepEqual(tree, expectedTree, `fixture extraction mismatch for ${spec.target}`);
      const libraryPath = path.join(directory, "libmpv.2.dylib");
      const actualArchs = run(lipo, ["-archs", libraryPath]).trim().split(/\s+/).sort();
      assert.deepEqual(actualArchs, [spec.arch], `wrong input architecture for ${spec.target}`);
      extracted[spec.target] = { ...spec, archivePath, directory, libraryPath, archiveSha256: sha256(fs.readFileSync(archivePath)) };
      inputRecords[spec.target] = {
        archive: spec.archive,
        archive_sha256: extracted[spec.target].archiveSha256,
        library_sha256: sha256(fs.readFileSync(libraryPath)),
        architecture: actualArchs,
      };
    }

    assert.deepEqual(Object.keys(builderReport.targets).sort(), [
      "linux-arm64", "linux-x64", "macos-arm64", "macos-x64", "win-arm64", "win-x64",
    ]);
    for (const item of Object.values(extracted)) {
      const row = builderReport.targets[item.target];
      assert.equal(row?.status, "success", `${item.target} must have successful builder evidence`);
      assert.equal(row?.smoke, "passed", `${item.target} must have passing builder smoke evidence`);
      assert.equal(row?.archive, `dist/${item.archive}`);
      assert.equal(row?.expected_archive, `dist/${item.archive}`);
      assert.equal(row?.sha256, item.archiveSha256, `${item.target} archive differs from the builder report`);
    }
    const reportBytes = builderReportBytes;
    const reportPath = builderReportPath;
    const reportSha256 = builderReportSha256;
    const sourceReport = builderReport;
    const fixtureCommit = builderReport.commit;
    const noticesByTarget = {};
    for (const item of Object.values(extracted)) {
      noticesByTarget[item.target] = Object.fromEntries(LEGAL_FILES.map((name) => [
        name,
        path.join(item.directory, name),
      ]));
      inputRecords[item.target].legal_file_sha256 = Object.fromEntries(Object.entries(noticesByTarget[item.target]).map(([name, filePath]) => [
        name,
        sha256(fs.readFileSync(filePath)),
      ]));
    }
    const armThirdPartyNotices = fs.readFileSync(noticesByTarget["macos-arm64"]["THIRD-PARTY-NOTICES.txt"]);
    const x64ThirdPartyNotices = fs.readFileSync(noticesByTarget["macos-x64"]["THIRD-PARTY-NOTICES.txt"]);
    assert.notDeepEqual(armThirdPartyNotices, x64ThirdPartyNotices,
      "per-architecture third-party notices must be tested with their actual distinct archive contents");

    const inputs = {};
    for (const item of Object.values(extracted)) {
      const librarySha = sha256(fs.readFileSync(item.libraryPath));
      const headerHashes = Object.fromEntries(Object.entries(makeHeaders(item.directory)).map(([name, filePath]) => [
        `include/mpv/${name}.h`, sha256(fs.readFileSync(filePath)),
      ]));
      const notices = noticesByTarget[item.target];
      const noticeHashes = Object.fromEntries(Object.entries(notices).map(([name, filePath]) => [name, sha256(fs.readFileSync(filePath))]));
      const receipt = {
        schema: "dacx.libmpv.mac-assembly-fixture-receipt.v1",
        fixture_only: true,
        version: sourceReport.version,
        commit: fixtureCommit,
        target: item.target,
        archive_name: item.archive,
        archive_sha256: item.archiveSha256,
        report_sha256: reportSha256,
        files: {
          "libmpv.2.dylib": librarySha,
          ...headerHashes,
          ...noticeHashes,
        },
      };
      const receiptPath = path.join(temporary, `${item.target}-source-receipt.json`);
      fs.writeFileSync(receiptPath, `${JSON.stringify(receipt, null, 2)}\n`, { flag: "wx" });
      inputs[item.target] = makeFixtureResult({
        target: item.target,
        directory: item.directory,
        archivePath: item.archivePath,
        reportPath,
        receiptPath,
        notices: noticesByTarget[item.target],
        reportSha256,
        version: sourceReport.version,
        commit: fixtureCommit,
      });
    }
    const arm64 = inputs["macos-arm64"];
    const x64 = inputs["macos-x64"];
    const outputRoot = path.join(evidenceRoot, "Frameworks");
    const result = await assembleUniversalFramework({ arm64, x64, outputRoot, fixtureOnly: true });

    assert.equal(fs.realpathSync(result.symlinkPath), fs.realpathSync(result.slicePath));
    const xcFrameworkEntries = fs.readdirSync(result.xcframeworkPath).sort();
    assert.deepEqual(xcFrameworkEntries, ["Info.plist", "macos-arm64_x86_64"]);
    assert.deepEqual(fs.readdirSync(result.slicePath), ["Mpv.framework"]);
    assert.deepEqual(run(lipo, ["-archs", result.binaryPath]).trim().split(/\s+/).sort(), ["arm64", "x86_64"]);
    assert.match(run(otool, ["-D", result.binaryPath]), /@rpath\/Mpv\.framework\/Versions\/A\/Mpv/);

    const frameworkRoot = result.frameworkPath;
    const resourceRoot = path.join(frameworkRoot, "Versions", "A", "Resources");
    for (const name of SHARED_LEGAL_FILES) {
      const filePath = noticesByTarget["macos-arm64"][name];
      assert.deepEqual(fs.readFileSync(path.join(resourceRoot, name)), fs.readFileSync(filePath), `notice not retained: ${name}`);
    }
    assert.deepEqual(fs.readFileSync(path.join(resourceRoot, "libmpv-report.json")), reportBytes);
    for (const target of ["macos-arm64", "macos-x64"]) {
      assert.deepEqual(
        fs.readFileSync(path.join(resourceRoot, `libmpv-source-receipt-${target}.json`)),
        fs.readFileSync(inputs[target].receiptPath),
      );
    }
    const provenance = JSON.parse(fs.readFileSync(path.join(resourceRoot, "dacx-libmpv-provenance.json"), "utf8"));
    assert.equal(provenance.fixture_only, true);
    assert.equal(provenance.commit, fixtureCommit);
    assert.equal(provenance.report_sha256, reportSha256);
    assert.deepEqual(Object.keys(provenance.binary_code_sha256).sort(), ["arm64", "x86_64"]);
    for (const target of ["macos-arm64", "macos-x64"]) {
      const noticeName = `THIRD-PARTY-NOTICES-${target}.txt`;
      const noticePath = noticesByTarget[target]["THIRD-PARTY-NOTICES.txt"];
      assert.deepEqual(fs.readFileSync(path.join(resourceRoot, noticeName)), fs.readFileSync(noticePath));
      assert.equal(provenance.targets[target].third_party_notices.resource, noticeName);
      assert.equal(provenance.targets[target].third_party_notices.sha256, sha256(fs.readFileSync(noticePath)));
    }
    run("codesign", ["--verify", "--deep", "--strict", result.frameworkPath]);

    const swiftSmoke = path.join(compilerRoot, "MpvSmoke.swift");
    fs.writeFileSync(swiftSmoke, [
      "import Mpv",
      "guard let handle = mpv_create() else { fatalError(\"mpv_create returned nil\") }",
      "mpv_terminate_destroy(handle)",
    ].join("\n") + "\n");
    const swiftTarget = "arm64e";
    run("xcrun", ["swiftc", "-target", `${swiftTarget}-apple-macosx15.0`, "-typecheck", "-F", result.slicePath,
      "-module-cache-path", swiftModuleCache, swiftSmoke]);

    const nativeSmokeRoot = path.join(evidenceRoot, "native-smoke");
    fs.mkdirSync(nativeSmokeRoot);
    const nativeSmoke = path.join(nativeSmokeRoot, "MpvSmoke.c");
    fs.writeFileSync(nativeSmoke, [
      "#include <mpv/client.h>",
      "int main(void) {",
      "  mpv_handle *handle = mpv_create();",
      "  if (handle == NULL) return 1;",
      "  mpv_terminate_destroy(handle);",
      "  return 0;",
      "}",
      "",
    ].join("\n"));
    const nativeExecutables = {};
    const runtimeChecks = {};
    for (const architecture of ["arm64", "x86_64"]) {
      const executable = path.join(nativeSmokeRoot, `MpvSmoke-${architecture}`);
      run("xcrun", ["clang", "-arch", architecture, "-F", result.slicePath, "-framework", "Mpv",
        `-Wl,-rpath,${result.slicePath}`, "-o", executable, nativeSmoke]);
      assert.match(run(otool, ["-L", executable]), /@rpath\/Mpv\.framework\/Versions\/A\/Mpv/,
        `${architecture} executable must load the framework using its stable @rpath install name`);
      nativeExecutables[architecture] = executable;
      runtimeChecks[architecture] = architecture === "x86_64"
        ? runNativeSmoke("arch", ["-x86_64", executable])
        : runNativeSmoke(executable, []);
      assert.equal(runtimeChecks[architecture].status, "passed", `${architecture} native libmpv smoke failed`);
    }

    const codeHashes = provenance.binary_code_sha256;
    for (const architecture of ["arm64", "x86_64"]) {
      const archKey = architecture === "arm64" ? "arm64" : "x64";
      assert.equal(codeSignatureFreeSliceSha256(result.binaryPath, archKey), codeHashes[architecture]);
    }
    const debugAppBinary = path.join(compilerRoot, "debug-Mpv");
    run(lipo, ["-thin", "arm64", result.binaryPath, "-output", debugAppBinary]);
    run("codesign", ["--force", "--sign", "-", "--timestamp=none", "--identifier", "com.dacx.fixture.debug", debugAppBinary]);
    run("codesign", ["--verify", "--strict", debugAppBinary]);
    assert.deepEqual(
      verifyAppBinaryPayload(debugAppBinary, result.binaryPath, codeHashes, "Debug"),
      ["arm64"],
      "Debug may embed a single-architecture CocoaPods copy",
    );
    const releaseAppBinary = path.join(compilerRoot, "release-Mpv");
    fs.copyFileSync(result.binaryPath, releaseAppBinary);
    run("codesign", ["--force", "--sign", "-", "--timestamp=none", "--identifier", "com.dacx.fixture.release", releaseAppBinary]);
    run("codesign", ["--verify", "--strict", releaseAppBinary]);
    assert.deepEqual(
      verifyAppBinaryPayload(releaseAppBinary, result.binaryPath, codeHashes, "Release"),
      ["arm64", "x86_64"],
      "Release must keep the universal code payload even when the app signature changes",
    );

    const providerPodspec = fs.readFileSync(path.join(ROOT, "libs/macos/media_kit_libs_macos_video/macos/media_kit_libs_macos_video.podspec"), "utf8");
    assert.match(providerPodspec, /vendored_frameworks\s*=\s*['"]Frameworks\/Mpv\.xcframework['"]/);
    assert.doesNotMatch(providerPodspec, /Avcodec|Avformat|Freetype|Fribidi|Mbedtls|Mbedcrypto|Uchardet/);
    const macBuild = fs.readFileSync(path.join(ROOT, "scripts/flutter-build-macos.js"), "utf8");
    assert.match(macBuild, /mac-libmpv-prepare\.js/);
    const xcodeProject = fs.readFileSync(path.join(ROOT, "macos/Runner.xcodeproj/project.pbxproj"), "utf8");
    assert.match(xcodeProject, /Verify prepared libmpv framework/);
    assert.match(xcodeProject, /node scripts\/mac-libmpv-prepare\.js --verify/);
    assert.match(xcodeProject, /node scripts\/mac-libmpv-prepare\.js --verify-app[^\n]*\$CONFIGURATION/);

    const frameworkTreeSha256 = treeDigest(result.xcframeworkPath);
    const nativeSmokeResults = Object.fromEntries(Object.entries(nativeExecutables).map(([architecture, executable]) => [
      architecture,
      {
        executable: `native-smoke/${path.basename(executable)}`,
        executable_sha256: sha256(fs.readFileSync(executable)),
        runtime: runtimeChecks[architecture],
      },
    ]));
    const artifact = {
      schema: "dacx.mac-libmpv-assembly.e2e.v1",
      status: Object.values(runtimeChecks).every((check) => check.status === "passed") ? "passed" : "partial",
      fixture_only: true,
      source_report_sha256: reportSha256,
      builder_report_success: sourceReport.success,
      builder_report_commit: fixtureCommit,
      inputs: inputRecords,
      output: {
        path: "Frameworks/Mpv.xcframework",
        architectures: ["arm64", "x86_64"],
        install_name: result.installName,
        binary_sha256: sha256(fs.readFileSync(result.binaryPath)),
        unsigned_code_sha256: provenance.binary_code_sha256,
        xcframework_tree_sha256: frameworkTreeSha256,
      },
      native_smoke: {
        source: "native-smoke/MpvSmoke.c",
        executions: nativeSmokeResults,
      },
      app_binary_verification: {
        debug_thinned_architectures: ["arm64"],
        release_architectures: ["arm64", "x86_64"],
        signed_binary_code_sha256: Object.fromEntries(["arm64", "x86_64"].map((architecture) => [
          architecture,
          codeSignatureFreeSliceSha256(releaseAppBinary, architecture === "arm64" ? "arm64" : "x64"),
        ])),
        status: "passed",
      },
      checks: [
        "archive entries and extracted files are regular and exact",
        "arm64 and x86_64 dylibs combine into one universal framework",
        "framework has the media_kit_video Mpv module, symlink, and rpath install name",
        "the framework has a verified ad hoc signature for unsigned local builds",
        "Swift imports Mpv and a native app links the framework through @rpath",
        "arm64 and Rosetta x86_64 executables call mpv_create and mpv_terminate_destroy",
        "debug accepts a signed single-architecture CocoaPods copy while release preserves the signed universal code payload",
        "signature-free release binary hashes match the prepared framework slices",
        "shared licenses, per-architecture third-party notices, source report, and both receipts are retained",
        "the podspec vendors only Mpv.xcframework and the npm build prepares it",
      ],
    };
    const serialized = `${JSON.stringify(artifact, null, 2)}\n`;
    fs.writeFileSync(path.join(evidenceRoot, "report.json"), serialized);
    fs.writeFileSync(path.join(evidenceRoot, "report.sha256"), `${sha256(serialized)}  report.json\n`);
    console.log(`macOS libmpv assembly E2E ${artifact.status}; fixture-only artifact: ${evidenceRoot}`);
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
    fs.rmSync(compilerRoot, { recursive: true, force: true });
  }
}

main().catch((error) => {
  console.error(`macOS libmpv assembly E2E failed: ${error.stack || error.message}`);
  process.exitCode = 1;
});
