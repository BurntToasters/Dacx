#!/usr/bin/env node
import crypto from "node:crypto";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { resolveLibmpvFiles } from "./get-libmpv.js";
import {
  assembleUniversalFramework,
  codePayloadSegments,
  codeSignatureFreeSliceSha256,
} from "./mac-libmpv-framework.js";
import { hasXcodebuildBinary, loadLocalDotEnv, resolveDeveloperDir } from "./xcode-env.js";

const ROOT = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const RELEASE_REPO = "https://github.com/BurntToasters/ffmpeg_osx-builder";
const TARGET_ARCHIVES = Object.freeze({
  "macos-arm64": "libmpv_macOS_arm64.7z",
  "macos-x64": "libmpv_macOS_x64.7z",
  "linux-arm64": "libmpv_linux_arm64.7z",
  "linux-x64": "libmpv_linux_x64.7z",
  "win-arm64": "libmpv_win_arm64.7z",
  "win-x64": "libmpv_win_x64.7z",
});
const LEGAL_FILES = Object.freeze([
  "DISTRIBUTION.md",
  "COPYING.LGPLv2.1",
  "Copyright",
  "THIRD-PARTY-NOTICES.txt",
]);
const SHARED_LEGAL_FILES = Object.freeze(LEGAL_FILES.filter((name) => name !== "THIRD-PARTY-NOTICES.txt"));
const TARGET_NOTICE_SOURCE = "THIRD-PARTY-NOTICES.txt";
const APP_ARCHITECTURES = Object.freeze(["arm64", "x86_64"]);
const SOURCE_FILE_NAMES = Object.freeze([
  "libmpv.2.dylib",
  "include/mpv/client.h",
  "include/mpv/render.h",
  "include/mpv/render_gl.h",
  "include/mpv/render_d3d11.h",
  "include/mpv/stream_cb.h",
  ...LEGAL_FILES,
]);
const FRAMEWORK_HEADER_NAMES = Object.freeze([
  "include/mpv/client.h",
  "include/mpv/render.h",
  "include/mpv/render_gl.h",
  "include/mpv/stream_cb.h",
]);
const LEGACY_FRAMEWORKS = Object.freeze([
  "Avcodec", "Avformat", "Freetype", "Fribidi", "Mbedtls", "Mbedcrypto",
  "Uchardet", "Png16", "Dav1d", "Harfbuzz", "Swresample", "Avfilter",
  "Avutil", "Swscale", "Xml2", "Ass", "Mbedx509",
]);
const REPORT_SHA256 = /^[a-f0-9]{64}$/;

function targetNoticeResourceName(target) {
  return `${TARGET_NOTICE_SOURCE.replace(/\.txt$/, "")}-${target}.txt`;
}

function sha256(value) {
  return crypto.createHash("sha256").update(value).digest("hex");
}

function regularFile(filePath, label) {
  const absolute = path.resolve(filePath);
  const stat = fs.lstatSync(absolute, { throwIfNoEntry: false });
  if (!stat?.isFile() || stat.isSymbolicLink() || stat.size === 0) {
    throw new Error(`${label} must be a nonempty regular file: ${absolute}`);
  }
  const bytes = fs.readFileSync(absolute);
  return { path: absolute, bytes, sha256: sha256(bytes) };
}

function readJson(file, label) {
  try {
    return JSON.parse(file.bytes.toString("utf8"));
  } catch (error) {
    throw new Error(`${label} is not valid JSON: ${error.message}`);
  }
}

function readPin(rootDir) {
  const pinPath = path.join(rootDir, ".libmpv");
  const file = regularFile(pinPath, "Production libmpv pin");
  const pin = readJson(file, "Production libmpv pin");
  if (pin === null || typeof pin !== "object" || Array.isArray(pin) ||
      Object.keys(pin).sort().join("\n") !== ["release_tag", "report_sha256", "report_url", "version"].join("\n")) {
    throw new Error("Invalid .libmpv pin: expected version, release_tag, report_url, and report_sha256.");
  }
  if (typeof pin.version !== "string" || !/^\d+\.\d+\.\d+$/.test(pin.version)) {
    throw new Error("Invalid .libmpv pin: version must be a stable x.y.z value.");
  }
  const releaseTag = `libmpv-${pin.version}`;
  const reportUrl = `${RELEASE_REPO}/releases/download/${releaseTag}/libmpv-report.json`;
  if (pin.release_tag !== releaseTag || pin.report_url !== reportUrl) {
    throw new Error(`Invalid .libmpv pin: release tag and report URL must identify ${releaseTag}.`);
  }
  if (pin.report_sha256 === "PENDING_PUBLICATION") {
    throw new Error("libmpv report SHA-256 is pending publication; refusing framework preparation.");
  }
  if (typeof pin.report_sha256 !== "string" || !REPORT_SHA256.test(pin.report_sha256)) {
    throw new Error("Invalid .libmpv pin: report_sha256 must be a lowercase SHA-256 digest.");
  }
  return { ...pin, releaseTag, reportUrl };
}

function parseReport(resources, pin) {
  const reportFile = regularFile(path.join(resources, "libmpv-report.json"), "Embedded libmpv report");
  if (reportFile.sha256 !== pin.report_sha256) {
    throw new Error("Embedded libmpv report SHA-256 differs from .libmpv.");
  }
  const report = readJson(reportFile, "Embedded libmpv report");
  if (!report || report.success !== true || report.version !== pin.version ||
      typeof report.commit !== "string" || !/^[a-f0-9]{40}$/.test(report.commit) ||
      typeof report.started_at !== "string" || Number.isNaN(Date.parse(report.started_at)) ||
      typeof report.finished_at !== "string" || Number.isNaN(Date.parse(report.finished_at)) ||
      !report.targets || typeof report.targets !== "object" || Array.isArray(report.targets)) {
    throw new Error("Embedded libmpv report does not describe a successful pinned release.");
  }
  const targetNames = Object.keys(TARGET_ARCHIVES).sort();
  if (Object.keys(report.targets).sort().join("\n") !== targetNames.join("\n")) {
    throw new Error("Embedded libmpv report does not contain all six targets.");
  }
  for (const [target, archive] of Object.entries(TARGET_ARCHIVES)) {
    const row = report.targets[target];
    if (!row || row.target !== target || row.status !== "success" || row.smoke !== "passed" ||
        row.archive !== `dist/${archive}` || row.expected_archive !== `dist/${archive}` ||
        !Number.isFinite(row.duration_ms) || row.duration_ms < 0 ||
        typeof row.sha256 !== "string" || !REPORT_SHA256.test(row.sha256)) {
      throw new Error(`Embedded libmpv report has incomplete evidence for ${target}.`);
    }
  }
  return { reportFile, report };
}

function assertLegacyFrameworksAbsent(frameworksDirectory) {
  const stat = fs.lstatSync(frameworksDirectory, { throwIfNoEntry: false });
  if (!stat?.isDirectory() || stat.isSymbolicLink()) {
    throw new Error(`Embedded frameworks directory is missing or invalid: ${frameworksDirectory}`);
  }
  const legacy = new Set(LEGACY_FRAMEWORKS.flatMap((name) => [`${name}.framework`, `${name}.xcframework`]));
  for (const name of fs.readdirSync(frameworksDirectory)) {
    if (legacy.has(name)) throw new Error(`Legacy media_kit framework remains embedded: ${name}`);
  }
}

function verifyResources(resources, pin, expectedCommit = null, headersRoot = null) {
  const { reportFile, report } = parseReport(resources, pin);
  if (expectedCommit && report.commit !== expectedCommit) {
    throw new Error("Embedded libmpv report commit differs from framework provenance.");
  }
  const provenanceFile = regularFile(path.join(resources, "dacx-libmpv-provenance.json"), "Framework provenance");
  const provenance = readJson(provenanceFile, "Framework provenance");
  if (!provenance || provenance.schema !== "dacx.libmpv.framework-provenance.v1" ||
      provenance.product !== "libmpv" || provenance.fixture_only !== false ||
      provenance.version !== pin.version || provenance.release_tag !== pin.releaseTag ||
      provenance.commit !== report.commit || provenance.report_sha256 !== reportFile.sha256 ||
      provenance.install_name !== "@rpath/Mpv.framework/Versions/A/Mpv" ||
      !provenance.targets || typeof provenance.targets !== "object" ||
      Object.keys(provenance.targets).sort().join("\n") !== ["macos-arm64", "macos-x64"].join("\n") ||
      !provenance.binary_code_sha256 || typeof provenance.binary_code_sha256 !== "object" ||
      Object.keys(provenance.binary_code_sha256).sort().join("\n") !== ["arm64", "x86_64"].join("\n") ||
      Object.values(provenance.binary_code_sha256).some((digest) => typeof digest !== "string" || !REPORT_SHA256.test(digest))) {
    throw new Error("Framework provenance does not match the pinned production report.");
  }
  const actualSharedNoticeHashes = {};
  for (const name of SHARED_LEGAL_FILES) {
    actualSharedNoticeHashes[name] = regularFile(path.join(resources, name), `Embedded release notice ${name}`).sha256;
  }
  let sharedHeaderHashes = null;
  for (const target of ["macos-arm64", "macos-x64"]) {
    const row = report.targets[target];
    const receiptName = `libmpv-source-receipt-${target}.json`;
    const receiptFile = regularFile(path.join(resources, receiptName), `Embedded source receipt ${target}`);
    const receipt = readJson(receiptFile, `Embedded source receipt ${target}`);
    const targetProvenance = provenance.targets[target];
    if (!receipt || receipt.schema !== "dacx.libmpv.source-receipt.v1" ||
        receipt.version !== pin.version || receipt.release_tag !== pin.releaseTag ||
        receipt.report_url !== pin.report_url || receipt.report_sha256 !== pin.report_sha256 ||
        receipt.commit !== report.commit || receipt.target !== target ||
        receipt.archive_name !== TARGET_ARCHIVES[target] || receipt.archive_sha256 !== row.sha256 ||
        !targetProvenance || targetProvenance.archive !== TARGET_ARCHIVES[target] ||
        targetProvenance.archive_sha256 !== row.sha256 || targetProvenance.receipt_sha256 !== receiptFile.sha256) {
      throw new Error(`Embedded source receipt does not bind ${target} to the pinned report.`);
    }
    if (!receipt.files || Object.keys(receipt.files).sort().join("\n") !== [...SOURCE_FILE_NAMES].sort().join("\n") ||
        targetProvenance.library_sha256 !== receipt.files["libmpv.2.dylib"]) {
      throw new Error(`Embedded source receipt has an invalid file manifest for ${target}.`);
    }
    if (Object.values(receipt.files).some((digest) => typeof digest !== "string" || !REPORT_SHA256.test(digest))) {
      throw new Error(`Embedded source receipt contains an invalid file digest for ${target}.`);
    }
    for (const name of SHARED_LEGAL_FILES) {
      if (receipt.files[name] !== actualSharedNoticeHashes[name]) {
        throw new Error(`Embedded release notice ${name} differs from the ${target} receipt.`);
      }
    }
    const targetNoticeName = targetNoticeResourceName(target);
    const targetNotice = regularFile(path.join(resources, targetNoticeName), `Embedded release notice ${targetNoticeName}`);
    if (receipt.files[TARGET_NOTICE_SOURCE] !== targetNotice.sha256 ||
        targetProvenance.third_party_notices?.resource !== targetNoticeName ||
        targetProvenance.third_party_notices?.sha256 !== targetNotice.sha256) {
      throw new Error(`Embedded third-party notices do not match the ${target} source receipt.`);
    }
    const fileHashes = {};
    for (const name of FRAMEWORK_HEADER_NAMES) {
      const headerName = path.basename(name);
      if (headersRoot) {
        const header = regularFile(path.join(headersRoot, headerName), `Embedded Mpv header ${headerName}`);
        if (receipt.files[name] !== header.sha256) {
          throw new Error(`Embedded Mpv header ${headerName} differs from the ${target} receipt.`);
        }
      }
      fileHashes[name] = receipt.files[name];
    }
    fileHashes["include/mpv/render_d3d11.h"] = receipt.files["include/mpv/render_d3d11.h"];
    if (sharedHeaderHashes && JSON.stringify(sharedHeaderHashes) !== JSON.stringify(fileHashes)) {
      throw new Error("The arm64 and x64 source receipts disagree on the public Mpv headers.");
    }
    sharedHeaderHashes = fileHashes;
  }
  return { report, reportFile, provenance };
}

function runChecked(command, args) {
  const result = spawnSync(command, args, { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] });
  if (result.error) throw new Error(`Could not run ${command}: ${result.error.message}`);
  if (result.status !== 0) {
    throw new Error(`${command} ${args.join(" ")} failed (${result.status}): ${result.stderr || result.stdout}`);
  }
  return result.stdout || "";
}

function verifyFramework(rootDir) {
  const pin = readPin(rootDir);
  const frameworksRoot = path.join(rootDir, "libs", "macos", "media_kit_libs_macos_video", "macos", "Frameworks");
  const xcframework = path.join(frameworksRoot, "Mpv.xcframework");
  const slice = path.join(xcframework, "macos-arm64_x86_64");
  const framework = path.join(slice, "Mpv.framework");
  const binary = path.join(framework, "Versions", "A", "Mpv");
  const resources = path.join(framework, "Versions", "A", "Resources");
  const headers = path.join(framework, "Versions", "A", "Headers");
  const symlink = path.join(frameworksRoot, ".symlinks", "mpv", "macos");
  const info = regularFile(path.join(xcframework, "Info.plist"), "Mpv XCFramework Info.plist");
  if (!info.bytes.toString("utf8").includes("macos-arm64_x86_64")) {
    throw new Error("Mpv XCFramework does not declare its universal macOS slice.");
  }
  const linkStat = fs.lstatSync(symlink, { throwIfNoEntry: false });
  if (!linkStat?.isSymbolicLink() || fs.realpathSync(symlink) !== fs.realpathSync(slice)) {
    throw new Error("media_kit_video's Frameworks/.symlinks/mpv/macos search path is invalid.");
  }
  regularFile(binary, "Universal Mpv.framework binary");
  const architectures = runChecked("/usr/bin/lipo", ["-archs", binary]).trim().split(/\s+/).sort();
  if (architectures.join("\n") !== "arm64\nx86_64") {
    throw new Error(`Mpv.framework is not universal: ${architectures.join(", ")}`);
  }
  if (!runChecked("/usr/bin/otool", ["-D", binary]).includes("@rpath/Mpv.framework/Versions/A/Mpv")) {
    throw new Error("Mpv.framework has an invalid install name.");
  }
  const verified = verifyResources(resources, pin, null, headers);
  for (const [arch, key] of [["arm64", "arm64"], ["x86_64", "x64"]]) {
    if (codeSignatureFreeSliceSha256(binary, key) !== verified.provenance.binary_code_sha256[arch]) {
      throw new Error(`Prepared Mpv.framework ${arch} code payload differs from its provenance.`);
    }
  }
  runChecked("/usr/bin/codesign", ["--verify", "--deep", "--strict", framework]);
  assertLegacyFrameworksAbsent(frameworksRoot);
  return { pin, ...verified, framework, frameworksRoot, xcframework, slice, binary, resources };
}

export function verifyAppBinaryPayload(appBinary, preparedBinary, expectedCodeHashes, configuration) {
  const architectures = runChecked("/usr/bin/lipo", ["-archs", appBinary]).trim().split(/\s+/).sort();
  if (architectures.length === 0 || architectures.some((arch) => !APP_ARCHITECTURES.includes(arch))) {
    throw new Error(`Embedded app has unsupported Mpv architectures: ${architectures.join(", ")}`);
  }
  if (configuration !== "Debug" && architectures.join("\n") !== ["arm64", "x86_64"].join("\n")) {
    throw new Error(`Embedded ${configuration} app must retain the universal Mpv.framework.`);
  }
  for (const arch of architectures) {
    const sourceArch = arch === "arm64" ? "arm64" : "x64";
    if (configuration === "Debug") {
      const appPayload = codePayloadSegments(appBinary, sourceArch);
      const preparedPayload = codePayloadSegments(preparedBinary, sourceArch);
      if (appPayload.uuid !== preparedPayload.uuid || appPayload.sha256 !== preparedPayload.sha256) {
        throw new Error(`Embedded Debug app ${arch} Mpv segments differ from the prepared libmpv binary.`);
      }
    } else {
      const appCodeSha256 = codeSignatureFreeSliceSha256(appBinary, sourceArch);
      if (appCodeSha256 !== expectedCodeHashes[arch] ||
          appCodeSha256 !== codeSignatureFreeSliceSha256(preparedBinary, sourceArch)) {
        throw new Error(`Embedded app ${arch} Mpv code differs from the prepared libmpv binary.`);
      }
    }
  }
  return architectures;
}

function verifyAppBundle(appPath, rootDir, configuration = "Release") {
  const app = path.resolve(appPath);
  const appStat = fs.lstatSync(app, { throwIfNoEntry: false });
  if (!appStat?.isDirectory() || appStat.isSymbolicLink() || !app.endsWith(".app")) {
    throw new Error(`macOS app bundle is missing or invalid: ${app}`);
  }
  const prepared = verifyFramework(rootDir);
  const appFrameworks = path.join(app, "Contents", "Frameworks");
  const embeddedFramework = path.join(appFrameworks, "Mpv.framework");
  const resources = path.join(embeddedFramework, "Versions", "A", "Resources");
  const pin = prepared.pin;
  const { report, reportFile } = verifyResources(
    resources,
    pin,
    prepared.report.commit,
  );
  const sourceResources = prepared.resources;
  const provenance = prepared.provenance;
  for (const name of [...SHARED_LEGAL_FILES,
    targetNoticeResourceName("macos-arm64"), targetNoticeResourceName("macos-x64"),
    "libmpv-report.json", "dacx-libmpv-provenance.json",
    "libmpv-source-receipt-macos-arm64.json", "libmpv-source-receipt-macos-x64.json"]) {
    const source = regularFile(path.join(sourceResources, name), `Prepared framework resource ${name}`);
    const embedded = regularFile(path.join(resources, name), `Embedded app resource ${name}`);
    if (!source.bytes.equals(embedded.bytes)) throw new Error(`Signed app input changed libmpv resource ${name}.`);
  }
  const appBinary = path.join(embeddedFramework, "Versions", "A", "Mpv");
  regularFile(appBinary, "Embedded universal Mpv.framework binary");
  if (!runChecked("/usr/bin/otool", ["-D", appBinary]).includes("@rpath/Mpv.framework/Versions/A/Mpv")) {
    throw new Error("Embedded app has an invalid universal Mpv.framework.");
  }
  verifyAppBinaryPayload(appBinary, prepared.binary, provenance.binary_code_sha256, configuration);
  runChecked("/usr/bin/codesign", ["--verify", "--deep", "--strict", embeddedFramework]);
  assertLegacyFrameworksAbsent(appFrameworks);
  return { app, report, reportSha256: reportFile.sha256 };
}

export async function prepareMacLibmpv({ rootDir = ROOT } = {}) {
  if (process.platform !== "darwin") throw new Error("macOS libmpv framework preparation requires macOS.");
  const root = path.resolve(rootDir);
  const pin = readPin(root);
  const arm64 = await resolveLibmpvFiles("macos-arm64", { rootDir: root });
  const x64 = await resolveLibmpvFiles("macos-x64", { rootDir: root });
  for (const result of [arm64, x64]) {
    if (result.version !== pin.version || result.reportSha256 !== pin.report_sha256) {
      throw new Error(`Resolver output for ${result.target} differs from the production pin.`);
    }
  }
  const outputRoot = path.join(root, "libs", "macos", "media_kit_libs_macos_video", "macos", "Frameworks");
  const result = await assembleUniversalFramework({ arm64, x64, outputRoot });
  verifyFramework(root);
  return result;
}

// Use the same Xcode as check:mac:toolchain and flutter-build-macos.js, including
// XCODE_DIR from the checkout's .env when CocoaPods runs this from macos/.
function applyDeveloperDir() {
  const before = { ...process.env };
  loadLocalDotEnv(path.join(ROOT, ".env"));
  const { effectiveDeveloperDir, source } = resolveDeveloperDir();
  for (const key of Object.keys(process.env)) {
    if (!(key in before)) delete process.env[key];
  }
  if (!effectiveDeveloperDir) return;
  if (!hasXcodebuildBinary(effectiveDeveloperDir)) {
    throw new Error(`${source} developer directory ${effectiveDeveloperDir} has no usr/bin/xcodebuild.`);
  }
  process.env.DEVELOPER_DIR = effectiveDeveloperDir;
  console.log(`Using DEVELOPER_DIR=${effectiveDeveloperDir} (source: ${source}).`);
}

async function main(argv = process.argv.slice(2)) {
  applyDeveloperDir();
  if (argv.length === 0) {
    const result = await prepareMacLibmpv();
    console.log(`Prepared universal Mpv.xcframework (${result.architectures.join(", ")}) from the pinned libmpv release.`);
    return;
  }
  if (argv.length === 1 && argv[0] === "--verify") {
    const result = verifyFramework(ROOT);
    console.log(`Verified universal Mpv.framework ${result.pin.release_tag} (${result.report.commit}).`);
    return;
  }
  if (argv.length === 2 && argv[0] === "--verify-app") {
    const result = verifyAppBundle(argv[1], ROOT);
    console.log(`Verified embedded Mpv.framework and release provenance in ${result.app}.`);
    return;
  }
  if (argv.length === 3 && argv[0] === "--verify-app") {
    const result = verifyAppBundle(argv[1], ROOT, argv[2]);
    console.log(`Verified embedded Mpv.framework and release provenance in ${result.app}.`);
    return;
  }
  throw new Error("Usage: node scripts/mac-libmpv-prepare.js [--verify | --verify-app APP.app [CONFIGURATION]]");
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main().catch((error) => {
    console.error(`macOS libmpv preparation failed: ${error.message}`);
    process.exitCode = 1;
  });
}
