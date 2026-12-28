import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";

const TARGETS = Object.freeze({
  arm64: "macos-arm64",
  x64: "macos-x64",
});
const ARCHS = Object.freeze({ arm64: "arm64", x64: "x86_64" });
const LIBMPV_VERSION = /^\d+\.\d+\.\d+$/;
const SHA256 = /^[a-f0-9]{64}$/;
const COMMIT = /^[a-f0-9]{40}$/;
const REPORT_SCHEMA = "dacx.libmpv.source-receipt.v1";
const FIXTURE_RECEIPT_SCHEMA = "dacx.libmpv.mac-assembly-fixture-receipt.v1";
const LIBRARY = "libmpv.2.dylib";
const INSTALL_NAME = "@rpath/Mpv.framework/Versions/A/Mpv";
const HEADER_KEYS = Object.freeze(["client", "render", "render_gl", "render_d3d11", "stream_cb"]);
const FRAMEWORK_HEADER_KEYS = Object.freeze(["client", "render", "render_gl", "stream_cb"]);
const LEGAL_FILES = Object.freeze([
  "DISTRIBUTION.md",
  "COPYING.LGPLv2.1",
  "Copyright",
  "THIRD-PARTY-NOTICES.txt",
]);
const SHARED_LEGAL_FILES = Object.freeze(LEGAL_FILES.filter((name) => name !== "THIRD-PARTY-NOTICES.txt"));
const TARGET_NOTICES = "THIRD-PARTY-NOTICES.txt";
const EXPECTED_RECEIPT_FILES = Object.freeze([
  LIBRARY,
  ...HEADER_KEYS.map((name) => `include/mpv/${name}.h`),
  ...LEGAL_FILES,
]);

function targetNoticeResourceName(target) {
  return `${TARGET_NOTICES.replace(/\.txt$/, "")}-${target}.txt`;
}

function sha256(value) {
  return crypto.createHash("sha256").update(value).digest("hex");
}

function runChecked(command, args, options = {}) {
  const result = spawnSync(command, args, {
    cwd: options.cwd,
    env: options.env || process.env,
    encoding: "utf8",
    maxBuffer: 16 * 1024 * 1024,
    stdio: ["ignore", "pipe", "pipe"],
  });
  if (result.error) throw new Error(`Could not run ${command}: ${result.error.message}`);
  if (result.status !== 0) {
    const detail = [result.stdout, result.stderr].filter(Boolean).join("\n").trim();
    throw new Error(`${command} ${args.join(" ")} failed (${result.status})${detail ? `: ${detail}` : ""}`);
  }
  return result.stdout || "";
}

function isInside(root, candidate) {
  const relative = path.relative(root, candidate);
  return relative === "" || (!relative.startsWith(`..${path.sep}`) && relative !== ".." && !path.isAbsolute(relative));
}

function regularFile(filePath, label, allowedRoot = null) {
  if (typeof filePath !== "string" || filePath.length === 0) {
    throw new Error(`${label} path is missing.`);
  }
  const absolute = path.resolve(filePath);
  const stat = fs.lstatSync(absolute, { throwIfNoEntry: false });
  if (!stat?.isFile() || stat.isSymbolicLink() || stat.size === 0) {
    throw new Error(`${label} must be a nonempty regular file: ${absolute}`);
  }
  const real = fs.realpathSync(absolute);
  if (allowedRoot && !isInside(allowedRoot, real)) {
    throw new Error(`${label} resolves outside its verified source directory: ${absolute}`);
  }
  return { path: absolute, bytes: fs.readFileSync(absolute), sha256: sha256(fs.readFileSync(absolute)) };
}

function realDirectory(directory, label) {
  const absolute = path.resolve(directory);
  const stat = fs.lstatSync(absolute, { throwIfNoEntry: false });
  if (!stat?.isDirectory() || stat.isSymbolicLink()) {
    throw new Error(`${label} must be a real directory: ${absolute}`);
  }
  return fs.realpathSync(absolute);
}

/** Hash one Mach-O architecture after removing its mutable code signature. */
export function codeSignatureFreeSliceSha256(binaryPath, architecture) {
  if (!ARCHS[architecture]) throw new Error(`Unsupported Mach-O architecture key ${architecture}.`);
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "dacx-mpv-code-hash-"));
  const slicePath = path.join(temporary, "Mpv");
  try {
    const architectures = runChecked("/usr/bin/lipo", ["-archs", binaryPath]).trim().split(/\s+/);
    if (!architectures.includes(ARCHS[architecture])) {
      throw new Error(`Mach-O binary does not contain ${ARCHS[architecture]}: ${binaryPath}`);
    }
    if (architectures.length === 1) fs.copyFileSync(binaryPath, slicePath);
    else runChecked("/usr/bin/lipo", ["-thin", ARCHS[architecture], binaryPath, "-output", slicePath]);
    const loadCommands = runChecked("/usr/bin/otool", ["-l", slicePath]);
    if (/\bcmd LC_CODE_SIGNATURE\b/.test(loadCommands)) {
      runChecked("/usr/bin/codesign", ["--remove-signature", slicePath]);
      if (/\bcmd LC_CODE_SIGNATURE\b/.test(runChecked("/usr/bin/otool", ["-l", slicePath]))) {
        throw new Error(`Could not remove the code signature from ${architecture} Mach-O slice.`);
      }
    }
    return sha256(fs.readFileSync(slicePath));
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
}

/** Hash executable/data segments after CocoaPods thins a Debug framework. */
export function codePayloadSegments(binaryPath, architecture) {
  if (!ARCHS[architecture]) throw new Error(`Unsupported Mach-O architecture key ${architecture}.`);
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "dacx-mpv-segment-hash-"));
  const slicePath = path.join(temporary, "Mpv");
  try {
    const architectures = runChecked("/usr/bin/lipo", ["-archs", binaryPath]).trim().split(/\s+/);
    if (!architectures.includes(ARCHS[architecture])) {
      throw new Error(`Mach-O binary does not contain ${ARCHS[architecture]}: ${binaryPath}`);
    }
    const fileInfo = runChecked("/usr/bin/lipo", ["-info", binaryPath]);
    if (/^Architectures in the fat file:/m.test(fileInfo)) {
      runChecked("/usr/bin/lipo", ["-thin", ARCHS[architecture], binaryPath, "-output", slicePath]);
    } else {
      fs.copyFileSync(binaryPath, slicePath);
    }

    let loadCommands = runChecked("/usr/bin/otool", ["-l", slicePath]);
    if (/\bcmd LC_CODE_SIGNATURE\b/.test(loadCommands)) {
      runChecked("/usr/bin/codesign", ["--remove-signature", slicePath]);
      loadCommands = runChecked("/usr/bin/otool", ["-l", slicePath]);
      if (/\bcmd LC_CODE_SIGNATURE\b/.test(loadCommands)) {
        throw new Error(`Could not remove the code signature from ${architecture} Mach-O slice.`);
      }
    }
    const bytes = fs.readFileSync(slicePath);
    let uuid = null;
    const segments = [];
    for (const command of loadCommands.split(/(?=^Load command \d+$)/m)) {
      if (/^\s*cmd LC_UUID\s*$/m.test(command)) {
        uuid = command.match(/^\s*uuid ([A-Fa-f0-9-]+)\s*$/m)?.[1] ?? null;
      }
      if (!/^\s*cmd LC_SEGMENT_64\s*$/m.test(command)) continue;
      const name = command.match(/^\s*segname (\S+)\s*$/m)?.[1];
      const fileoff = Number(command.match(/^\s*fileoff (\d+)\s*$/m)?.[1]);
      const filesize = Number(command.match(/^\s*filesize (\d+)\s*$/m)?.[1]);
      if (!name || !Number.isSafeInteger(fileoff) || !Number.isSafeInteger(filesize) ||
          fileoff < 0 || filesize < 0 || fileoff + filesize > bytes.length) {
        throw new Error(`Invalid Mach-O segment table in ${binaryPath}.`);
      }
      if (filesize > 0 && name !== "__LINKEDIT") segments.push({ name, fileoff, filesize });
    }
    if (!uuid || !segments.some(({ name }) => name === "__TEXT")) {
      throw new Error(`Mach-O binary is missing its UUID or executable segment: ${binaryPath}`);
    }
    if (new Set(segments.map(({ name }) => name)).size !== segments.length) {
      throw new Error(`Mach-O binary has duplicate loadable segments: ${binaryPath}`);
    }

    const hash = crypto.createHash("sha256");
    for (const { name, fileoff, filesize } of segments) {
      hash.update(`${name}:${fileoff}:${filesize}\0`);
      hash.update(bytes.subarray(fileoff, fileoff + filesize));
    }
    return { uuid: uuid.toUpperCase(), sha256: hash.digest("hex") };
  } finally {
    fs.rmSync(temporary, { recursive: true, force: true });
  }
}

function parseJson(file, label) {
  try {
    return JSON.parse(file.bytes.toString("utf8"));
  } catch (error) {
    throw new Error(`${label} is not valid JSON: ${error.message}`);
  }
}

function object(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function assertExactKeys(value, expected, label) {
  if (!object(value) || Object.keys(value).sort().join("\n") !== [...expected].sort().join("\n")) {
    throw new Error(`${label} has missing or unexpected file entries.`);
  }
}

function targetFileMap(result, root) {
  const files = { [LIBRARY]: result.libraryPath };
  for (const key of HEADER_KEYS) files[`include/mpv/${key}.h`] = result.headers[key];
  for (const name of LEGAL_FILES) files[name] = result.notices[name];
  const hashes = {};
  for (const [name, filePath] of Object.entries(files)) {
    const source = regularFile(filePath, `${result.target} ${name}`, root);
    hashes[name] = source.sha256;
  }
  return { files, hashes };
}

function validateFixtureResult(result, expectedTarget, root, report, reportFile, reportSha256) {
  const row = report.targets[result.target];
  if (!object(row) || row.target !== result.target || row.status !== "success" || row.smoke !== "passed" ||
      row.archive !== `dist/${result.archiveName}` || row.expected_archive !== `dist/${result.archiveName}` ||
      row.sha256 !== result.archiveSha256) {
    throw new Error(`Fixture report does not validate ${result.target}.`);
  }
  if (result.target !== expectedTarget || result.version !== report.version || result.commit !== report.commit ||
      result.reportSha256 !== reportSha256 || !SHA256.test(result.archiveSha256)) {
    throw new Error(`Fixture provenance differs for ${expectedTarget}.`);
  }
  const reportBytes = regularFile(result.sourceReportPath, `${result.target} fixture source report`).bytes;
  if (!reportBytes.equals(reportFile.bytes)) throw new Error("The two fixture source reports do not match byte for byte.");
  const receiptFile = regularFile(result.receiptPath, `${result.target} fixture source receipt`);
  const receipt = parseJson(receiptFile, `${result.target} fixture source receipt`);
  if (!object(receipt) || receipt.schema !== FIXTURE_RECEIPT_SCHEMA || receipt.fixture_only !== true ||
      receipt.version !== result.version || receipt.commit !== result.commit || receipt.target !== result.target ||
      receipt.archive_name !== result.archiveName || receipt.archive_sha256 !== result.archiveSha256 ||
      receipt.report_sha256 !== reportSha256) {
    throw new Error(`Fixture source receipt does not bind ${expectedTarget} to its report and archive.`);
  }
  const sourceFiles = targetFileMap(result, root);
  assertExactKeys(receipt.files, EXPECTED_RECEIPT_FILES, `${result.target} fixture receipt`);
  for (const [name, digest] of Object.entries(sourceFiles.hashes)) {
    if (receipt.files[name] !== digest) throw new Error(`${result.target} fixture receipt hash mismatch for ${name}.`);
  }
  return { ...sourceFiles, reportFile, receiptFile, receipt };
}

function validateProductionResult(result, expectedTarget, root, report, reportFile, reportSha256) {
  const row = report.targets[result.target];
  if (!object(row) || row.target !== result.target || row.status !== "success" || row.smoke !== "passed" ||
      row.archive !== `dist/${result.archiveName}` || row.expected_archive !== `dist/${result.archiveName}` ||
      row.sha256 !== result.archiveSha256) {
    throw new Error(`Pinned libmpv source report does not validate ${result.target}.`);
  }
  if (result.target !== expectedTarget || result.version !== report.version || result.commit !== report.commit ||
      result.reportSha256 !== reportSha256 || !SHA256.test(result.archiveSha256)) {
    throw new Error(`Verified resolver provenance differs for ${expectedTarget}.`);
  }
  const reportBytes = regularFile(result.sourceReportPath, `${result.target} source report`).bytes;
  if (!reportBytes.equals(reportFile.bytes)) throw new Error("The two resolver source reports do not match byte for byte.");
  const receiptFile = regularFile(result.receiptPath, `${result.target} source receipt`);
  const receipt = parseJson(receiptFile, `${result.target} source receipt`);
  if (!object(receipt) || receipt.schema !== REPORT_SCHEMA || receipt.version !== result.version ||
      receipt.release_tag !== `libmpv-${result.version}` || receipt.commit !== result.commit ||
      receipt.target !== result.target || receipt.archive_name !== result.archiveName ||
      receipt.archive_sha256 !== result.archiveSha256 || receipt.report_sha256 !== reportSha256) {
    throw new Error(`Resolver source receipt does not bind ${expectedTarget} to the pinned release.`);
  }
  const sourceFiles = targetFileMap(result, root);
  assertExactKeys(receipt.files, EXPECTED_RECEIPT_FILES, `${result.target} receipt`);
  for (const [name, digest] of Object.entries(sourceFiles.hashes)) {
    if (receipt.files[name] !== digest) throw new Error(`${result.target} receipt hash mismatch for ${name}.`);
  }
  return { ...sourceFiles, reportFile, receiptFile, receipt };
}

function inspectTarget(result, expectedTarget, fixtureOnly, reportFile, reportSha256) {
  if (!object(result)) throw new Error(`Resolver result for ${expectedTarget} is invalid.`);
  const expectedKeys = ["client", "render", "render_gl", "render_d3d11", "stream_cb"];
  if (!object(result.headers) || Object.keys(result.headers).sort().join("\n") !== expectedKeys.sort().join("\n")) {
    throw new Error(`${expectedTarget} resolver did not provide the expected libmpv headers.`);
  }
  const root = realDirectory(result.directory, `${expectedTarget} resolver directory`);
  if (path.resolve(result.includeDir) !== path.join(path.resolve(result.directory), "include", "mpv")) {
    throw new Error(`${expectedTarget} includeDir must point to include/mpv.`);
  }
  realDirectory(result.includeDir, `${expectedTarget} includeDir`);
  for (const key of HEADER_KEYS) {
    const expected = path.join(path.resolve(result.directory), "include", "mpv", `${key}.h`);
    if (path.resolve(result.headers[key]) !== expected) {
      throw new Error(`${expectedTarget} header ${key} is outside include/mpv.`);
    }
  }
  if (!object(result.notices) || Object.keys(result.notices).sort().join("\n") !== [...LEGAL_FILES].sort().join("\n")) {
    throw new Error(`${expectedTarget} resolver did not provide all release notices.`);
  }
  for (const name of LEGAL_FILES) {
    if (path.resolve(result.notices[name]) !== path.join(path.resolve(result.directory), name)) {
      throw new Error(`${expectedTarget} notice ${name} is outside the verified directory.`);
    }
  }
  const library = regularFile(result.libraryPath, `${expectedTarget} library`, root);
  if (path.resolve(result.libraryPath) !== path.join(path.resolve(result.directory), LIBRARY)) {
    throw new Error(`${expectedTarget} libraryPath does not point to ${LIBRARY}.`);
  }
  const version = result.version;
  if (typeof version !== "string" || !LIBMPV_VERSION.test(version) ||
      typeof result.commit !== "string" || !COMMIT.test(result.commit) ||
      typeof result.archiveSha256 !== "string" || !SHA256.test(result.archiveSha256) ||
      typeof result.reportSha256 !== "string" || !SHA256.test(result.reportSha256)) {
    throw new Error(`${expectedTarget} resolver version or provenance digest is invalid.`);
  }
  const report = parseJson(reportFile, "libmpv source report");
  if (!object(report) || report.version !== version || report.commit !== result.commit ||
      (!fixtureOnly && report.success !== true) ||
      !object(report.targets) || !SHA256.test(reportSha256)) {
    throw new Error("The resolver source report does not describe a successful matching build.");
  }
  const expectedReportTargets = [
    "macos-arm64", "macos-x64", "linux-arm64", "linux-x64", "win-arm64", "win-x64",
  ].sort();
  if (Object.keys(report.targets).sort().join("\n") !== expectedReportTargets.join("\n")) {
    throw new Error("The resolver source report does not contain all six release targets.");
  }
  const receiptFile = regularFile(result.receiptPath, `${expectedTarget} source receipt`);
  const receipt = parseJson(receiptFile, `${expectedTarget} source receipt`);
  if (fixtureOnly) {
    if (receipt.schema !== FIXTURE_RECEIPT_SCHEMA || receipt.fixture_only !== true) {
      throw new Error("Fixture-only framework assembly requires an explicitly marked fixture receipt.");
    }
    return {
      root,
      library,
      ...validateFixtureResult({ ...result, archiveName: receipt.archive_name }, expectedTarget, root, report, reportFile, reportSha256),
      report,
    };
  }
  if (report.fixture_only === true) {
    throw new Error("Fixture provenance cannot be used for a production framework.");
  }
  return {
    root,
    library,
    ...validateProductionResult({
      ...result,
      archiveName: result.target === "macos-arm64" ? "libmpv_macOS_arm64.7z" : "libmpv_macOS_x64.7z",
    }, expectedTarget, root, report, reportFile, reportSha256),
    report,
  };
}

function writeFile(filePath, content) {
  fs.writeFileSync(filePath, content, { flag: "wx", mode: 0o644 });
}

function writeVersionedFramework(frameworkPath, arm64, x64, reportFile, metadata) {
  const versionRoot = path.join(frameworkPath, "Versions", "A");
  const headersRoot = path.join(versionRoot, "Headers");
  const modulesRoot = path.join(versionRoot, "Modules");
  const resourcesRoot = path.join(versionRoot, "Resources");
  fs.mkdirSync(headersRoot, { recursive: true });
  fs.mkdirSync(modulesRoot, { recursive: true });
  fs.mkdirSync(resourcesRoot, { recursive: true });

  const binaryPath = path.join(versionRoot, "Mpv");
  runChecked("/usr/bin/lipo", ["-create", arm64.library.path, x64.library.path, "-output", binaryPath]);
  fs.chmodSync(binaryPath, 0o755);
  runChecked("/usr/bin/install_name_tool", ["-id", INSTALL_NAME, binaryPath]);
  const binaryLoadCommands = runChecked("/usr/bin/otool", ["-l", binaryPath]);
  if (/\bcmd LC_CODE_SIGNATURE\b/.test(binaryLoadCommands)) {
    runChecked("/usr/bin/codesign", ["--remove-signature", binaryPath]);
  }
  // Hash the binary signed, as every later check sees it: codesign does not
  // promise that sign + remove gives back the bytes of an unsigned binary.
  runChecked("/usr/bin/codesign", ["--force", "--sign", "-", "--timestamp=none", binaryPath]);
  const architectures = runChecked("/usr/bin/lipo", ["-archs", binaryPath]).trim().split(/\s+/).sort();
  if (architectures.join("\n") !== ["arm64", "x86_64"].join("\n")) {
    throw new Error(`Universal framework has wrong architectures: ${architectures.join(", ")}`);
  }
  if (!runChecked("/usr/bin/otool", ["-D", binaryPath]).includes(INSTALL_NAME)) {
    throw new Error(`Framework install name is not ${INSTALL_NAME}.`);
  }
  const binaryCodeSha256 = {
    arm64: codeSignatureFreeSliceSha256(binaryPath, "arm64"),
    x86_64: codeSignatureFreeSliceSha256(binaryPath, "x64"),
  };

  for (const key of FRAMEWORK_HEADER_KEYS) {
    const source = arm64.files[`include/mpv/${key}.h`];
    fs.copyFileSync(source, path.join(headersRoot, `${key}.h`), fs.constants.COPYFILE_EXCL);
  }
  writeFile(path.join(headersRoot, "Mpv.h"), [
    '#import "client.h"',
    '#import "render.h"',
    '#import "render_gl.h"',
    '#import "stream_cb.h"',
    "",
  ].join("\n"));
  writeFile(path.join(modulesRoot, "module.modulemap"), [
    "framework module Mpv {",
    '  umbrella header "Mpv.h"',
    "  export *",
    "  module * { export * }",
    "}",
    "",
  ].join("\n"));

  const info = [
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
    "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">",
    "<plist version=\"1.0\"><dict>",
    "<key>CFBundleDevelopmentRegion</key><string>en</string>",
    "<key>CFBundleExecutable</key><string>Mpv</string>",
    "<key>CFBundleIdentifier</key><string>run.rosie.dacx.Mpv</string>",
    "<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>",
    "<key>CFBundleName</key><string>Mpv</string>",
    "<key>CFBundlePackageType</key><string>FMWK</string>",
    `<key>CFBundleShortVersionString</key><string>${metadata.version}</string>`,
    `<key>CFBundleVersion</key><string>${metadata.version}</string>`,
    "</dict></plist>",
    "",
  ].join("\n");
  writeFile(path.join(resourcesRoot, "Info.plist"), info);

  for (const name of SHARED_LEGAL_FILES) {
    fs.copyFileSync(arm64.files[name], path.join(resourcesRoot, name), fs.constants.COPYFILE_EXCL);
  }
  for (const [target, result] of [["macos-arm64", arm64], ["macos-x64", x64]]) {
    fs.copyFileSync(result.files[TARGET_NOTICES], path.join(resourcesRoot, targetNoticeResourceName(target)),
      fs.constants.COPYFILE_EXCL);
  }
  writeFile(path.join(resourcesRoot, "libmpv-report.json"), reportFile.bytes);
  for (const [target, result] of [["macos-arm64", arm64], ["macos-x64", x64]]) {
    fs.copyFileSync(result.receiptFile.path,
      path.join(resourcesRoot, `libmpv-source-receipt-${target}.json`), fs.constants.COPYFILE_EXCL);
  }
  const provenance = {
    schema: "dacx.libmpv.framework-provenance.v1",
    product: "libmpv",
    version: metadata.version,
    release_tag: `libmpv-${metadata.version}`,
    commit: metadata.commit,
    report_sha256: metadata.reportSha256,
    fixture_only: metadata.fixtureOnly,
    install_name: INSTALL_NAME,
    binary_code_sha256: binaryCodeSha256,
    targets: {
      "macos-arm64": {
        archive: "libmpv_macOS_arm64.7z",
        archive_sha256: arm64.receipt.archive_sha256,
        library_sha256: arm64.library.sha256,
        receipt_sha256: arm64.receiptFile.sha256,
        third_party_notices: {
          resource: targetNoticeResourceName("macos-arm64"),
          sha256: arm64.hashes[TARGET_NOTICES],
        },
      },
      "macos-x64": {
        archive: "libmpv_macOS_x64.7z",
        archive_sha256: x64.receipt.archive_sha256,
        library_sha256: x64.library.sha256,
        receipt_sha256: x64.receiptFile.sha256,
        third_party_notices: {
          resource: targetNoticeResourceName("macos-x64"),
          sha256: x64.hashes[TARGET_NOTICES],
        },
      },
    },
  };
  writeFile(path.join(resourcesRoot, "dacx-libmpv-provenance.json"), `${JSON.stringify(provenance, null, 2)}\n`);

  fs.symlinkSync("A", path.join(frameworkPath, "Versions", "Current"));
  for (const name of ["Mpv", "Headers", "Modules", "Resources"]) {
    fs.symlinkSync(`Versions/Current/${name}`, path.join(frameworkPath, name));
  }
  return { binaryPath, resourcesRoot };
}

function assertNoLegacyFrameworks(outputRoot) {
  const stat = fs.lstatSync(outputRoot, { throwIfNoEntry: false });
  if (stat && (!stat.isDirectory() || stat.isSymbolicLink())) {
    throw new Error(`Framework output root must be a real directory: ${outputRoot}`);
  }
  if (!stat) return;
  for (const name of fs.readdirSync(outputRoot)) {
    if (name === ".symlinks" || name === "Mpv.xcframework") continue;
    if (/\.(?:xcframework|framework)$/i.test(name)) {
      throw new Error(`Legacy or unexpected framework is present beside Mpv: ${name}`);
    }
  }
}

function setSliceSymlink(outputRoot, sliceName) {
  const linkDirectory = path.join(outputRoot, ".symlinks", "mpv");
  fs.mkdirSync(linkDirectory, { recursive: true });
  const linkPath = path.join(linkDirectory, "macos");
  const existing = fs.lstatSync(linkPath, { throwIfNoEntry: false });
  if (existing && !existing.isSymbolicLink()) {
    throw new Error(`Refusing to replace non-symlink media_kit framework path ${linkPath}`);
  }
  const temporaryLink = path.join(linkDirectory, `.macos-${process.pid}-${crypto.randomBytes(6).toString("hex")}`);
  fs.symlinkSync(path.relative(linkDirectory, sliceName), temporaryLink);
  try {
    fs.renameSync(temporaryLink, linkPath);
  } catch (error) {
    fs.rmSync(temporaryLink, { force: true });
    throw error;
  }
  return linkPath;
}

function publishDirectory(staged, destination, outputRoot, slicePath) {
  const symlinkPath = path.join(outputRoot, ".symlinks", "mpv", "macos");
  const existing = fs.lstatSync(destination, { throwIfNoEntry: false });
  if (existing && (!existing.isDirectory() || existing.isSymbolicLink())) {
    throw new Error(`Refusing to replace non-directory framework output ${destination}`);
  }
  const oldLink = fs.lstatSync(symlinkPath, { throwIfNoEntry: false });
  if (oldLink && !oldLink.isSymbolicLink()) {
    throw new Error(`Refusing to replace non-symlink media_kit framework path ${symlinkPath}`);
  }
  const backup = existing ? `${destination}.previous-${process.pid}-${crypto.randomBytes(5).toString("hex")}` : null;
  const oldLinkTarget = oldLink ? fs.readlinkSync(symlinkPath) : null;
  if (backup) fs.renameSync(destination, backup);
  try {
    fs.renameSync(staged, destination);
    setSliceSymlink(outputRoot, slicePath);
    if (backup) fs.rmSync(backup, { recursive: true, force: true });
  } catch (error) {
    fs.rmSync(destination, { recursive: true, force: true });
    if (backup) fs.renameSync(backup, destination);
    if (oldLinkTarget !== null) {
      const directory = path.dirname(symlinkPath);
      const restore = path.join(directory, `.macos-restore-${process.pid}-${crypto.randomBytes(5).toString("hex")}`);
      fs.symlinkSync(oldLinkTarget, restore);
      fs.renameSync(restore, symlinkPath);
    } else {
      fs.rmSync(symlinkPath, { force: true });
    }
    throw error;
  }
}

/** Assemble the two verified Mac dylibs into the single framework linked by media_kit_video. */
export async function assembleUniversalFramework({ arm64, x64, outputRoot, fixtureOnly = false }) {
  if (process.platform !== "darwin") throw new Error("Universal Mpv.framework assembly requires macOS.");
  if (!outputRoot) throw new Error("Mpv framework output root is required.");
  const outputDirectory = path.resolve(outputRoot);
  assertNoLegacyFrameworks(outputDirectory);
  fs.mkdirSync(outputDirectory, { recursive: true });

  if (!object(arm64) || !object(x64) || arm64.target !== TARGETS.arm64 || x64.target !== TARGETS.x64) {
    throw new Error("Universal Mpv.framework assembly needs the macos-arm64 and macos-x64 resolver results.");
  }
  if (arm64.version !== x64.version || arm64.commit !== x64.commit ||
      arm64.reportSha256 !== x64.reportSha256) {
    throw new Error("The two macOS libmpv targets do not come from one release report and commit.");
  }
  const version = arm64.version;
  const commit = arm64.commit;
  const reportFile = regularFile(arm64.sourceReportPath, "libmpv source report");
  const reportSha256 = sha256(reportFile.bytes);
  if (reportSha256 !== arm64.reportSha256 || reportSha256 !== x64.reportSha256) {
    throw new Error("The source report digest differs from the resolver pin.");
  }

  const report = parseJson(reportFile, "libmpv source report");
  if (!object(report) || (!fixtureOnly && report.success !== true) || report.version !== version || report.commit !== commit) {
    throw new Error("The source report does not describe a successful matching libmpv build.");
  }
  if (!fixtureOnly && report.fixture_only === true) {
    throw new Error("Fixture provenance cannot be used for a production framework.");
  }

  const validated = {};
  for (const [archKey, result] of [["arm64", arm64], ["x64", x64]]) {
    const expectedTarget = TARGETS[archKey];
    validated[archKey] = inspectTarget(result, expectedTarget, fixtureOnly, reportFile, reportSha256);
    const actualArchs = runChecked("/usr/bin/lipo", ["-archs", validated[archKey].library.path]).trim().split(/\s+/).sort();
    if (actualArchs.join("\n") !== `${ARCHS[archKey]}`) {
      throw new Error(`${expectedTarget} library contains the wrong architectures: ${actualArchs.join(", ")}`);
    }
  }

  for (const name of [...HEADER_KEYS.map((key) => `include/mpv/${key}.h`), ...SHARED_LEGAL_FILES]) {
    if (validated.arm64.hashes[name] !== validated.x64.hashes[name]) {
      throw new Error(`The macOS targets disagree on shared header or notice ${name}.`);
    }
  }

  const destination = path.join(outputDirectory, "Mpv.xcframework");
  const stagingRoot = fs.mkdtempSync(path.join(outputDirectory, ".mac-libmpv-stage-"));
  const stagedFramework = path.join(stagingRoot, "Mpv.framework");
  const stagedXCFramework = path.join(stagingRoot, "Mpv.xcframework");
  const sliceName = "macos-arm64_x86_64";
  const symlinkPath = path.join(outputDirectory, ".symlinks", "mpv", "macos");
  try {
    writeVersionedFramework(stagedFramework, validated.arm64, validated.x64, reportFile, {
      version,
      commit,
      reportSha256,
      fixtureOnly,
    });
    runChecked("xcodebuild", ["-create-xcframework", "-framework", stagedFramework, "-output", stagedXCFramework]);
    const slicePath = path.join(stagedXCFramework, sliceName);
    const sliceStat = fs.lstatSync(slicePath, { throwIfNoEntry: false });
    if (!sliceStat?.isDirectory() || sliceStat.isSymbolicLink() ||
        !fs.existsSync(path.join(slicePath, "Mpv.framework", "Mpv"))) {
      throw new Error("xcodebuild did not create the expected universal macOS XCFramework slice.");
    }
    const stagedSliceFramework = path.join(slicePath, "Mpv.framework");
    const stagedProvenance = JSON.parse(fs.readFileSync(path.join(stagedSliceFramework,
      "Versions", "A", "Resources", "dacx-libmpv-provenance.json"), "utf8"));
    for (const architecture of ["arm64", "x64"]) {
      if (codeSignatureFreeSliceSha256(path.join(stagedSliceFramework, "Versions", "A", "Mpv"), architecture) !==
          stagedProvenance.binary_code_sha256?.[ARCHS[architecture]]) {
        throw new Error(`xcodebuild changed the ${ARCHS[architecture]} libmpv code payload.`);
      }
    }
    runChecked("/usr/bin/codesign", ["--force", "--sign", "-", "--timestamp=none", stagedSliceFramework]);
    runChecked("/usr/bin/codesign", ["--verify", "--deep", "--strict", stagedSliceFramework]);
    publishDirectory(stagedXCFramework, destination, outputDirectory, path.join(destination, sliceName));
    const finalSlice = path.join(destination, sliceName);
    const finalFramework = path.join(finalSlice, "Mpv.framework");
    const finalBinary = path.join(finalFramework, "Versions", "A", "Mpv");
    const finalArchitectures = runChecked("/usr/bin/lipo", ["-archs", finalBinary]).trim().split(/\s+/).sort();
    if (finalArchitectures.join("\n") !== "arm64\nx86_64" ||
        !runChecked("/usr/bin/otool", ["-D", finalBinary]).includes(INSTALL_NAME)) {
      throw new Error("Installed XCFramework failed its final architecture or install-name check.");
    }
    runChecked("/usr/bin/codesign", ["--verify", "--deep", "--strict", finalFramework]);
    return {
      xcframeworkPath: destination,
      slicePath: finalSlice,
      frameworkPath: finalFramework,
      binaryPath: finalBinary,
      symlinkPath,
      installName: INSTALL_NAME,
      architectures: finalArchitectures,
      fixtureOnly,
      sourceReportSha256: reportSha256,
    };
  } finally {
    fs.rmSync(stagingRoot, { recursive: true, force: true });
  }
}
