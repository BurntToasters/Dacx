#!/usr/bin/env node

import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { EXPECTED_TARGETS, resolveLibmpvFiles } from "./get-libmpv.js";

const ROOT = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const REPORT_SCHEMA = "dacx.libmpv.source-receipt.v1";
const HEADER_NAMES = Object.freeze([
  "client.h",
  "render.h",
  "render_gl.h",
  "render_d3d11.h",
  "stream_cb.h",
]);
const WINDOWS_PAYLOAD_NAMES = Object.freeze([
  "libmpv-2.dll",
  "include/mpv/client.h",
  "include/mpv/render.h",
  "include/mpv/render_gl.h",
  "include/mpv/render_d3d11.h",
  "include/mpv/stream_cb.h",
  "DISTRIBUTION.md",
  "COPYING.LGPLv2.1",
  "Copyright",
  "THIRD-PARTY-NOTICES.txt",
  "libmpv.dll.a",
].sort());
const STAGE_LOCK_WAIT_MS = 120_000;
const STAGE_LOCK_POLL_MS = 40;
export const WINDOWS_RUNTIME_FILES = Object.freeze([
  "libmpv-2.dll",
  "DISTRIBUTION.md",
  "COPYING.LGPLv2.1",
  "Copyright",
  "THIRD-PARTY-NOTICES.txt",
  "source-report.json",
  "source-receipt.json",
]);

function sha256(bytes) {
  return crypto.createHash("sha256").update(bytes).digest("hex");
}

function fileSha256(filePath) {
  return sha256(fs.readFileSync(filePath));
}

function regularFile(filePath, label) {
  const stat = fs.lstatSync(filePath, { throwIfNoEntry: false });
  if (!stat?.isFile() || stat.isSymbolicLink() || stat.size <= 0) {
    throw new Error(`${label} must be a nonempty regular file: ${filePath}`);
  }
}

export function windowsLibmpvSourceFiles(resolved) {
  if (!resolved || resolved.target !== "win-x64" || typeof resolved.version !== "string" || !/^\d+\.\d+\.\d+$/.test(resolved.version)) {
    throw new Error("Windows libmpv staging requires a verified win-x64 resolver result.");
  }
  const sourceReport = fs.readFileSync(resolved.sourceReportPath);
  if (sha256(sourceReport) !== resolved.reportSha256) {
    throw new Error("Resolved Windows libmpv source report SHA-256 differs from its pin.");
  }
  const report = JSON.parse(sourceReport.toString("utf8"));
  const receiptBytes = fs.readFileSync(resolved.receiptPath);
  const receipt = JSON.parse(receiptBytes.toString("utf8"));
  if (!report.success || report.version !== resolved.version || report.commit !== resolved.commit ||
      report.targets?.["win-x64"]?.sha256 !== resolved.archiveSha256 ||
      receipt.schema !== REPORT_SCHEMA || receipt.version !== resolved.version ||
      receipt.commit !== resolved.commit || receipt.target !== "win-x64" ||
      receipt.report_sha256 !== resolved.reportSha256 || receipt.archive_sha256 !== resolved.archiveSha256 ||
      receipt.archive_name !== "libmpv_win_x64.7z") {
    throw new Error("Resolved Windows libmpv receipt does not match its report and archive.");
  }

  const files = {
    "libmpv-2.dll": resolved.libraryPath,
    "libmpv.dll.a": resolved.importLibraryPath,
  };
  for (const name of HEADER_NAMES) files[`include/mpv/${name}`] = resolved.headers[name.slice(0, -2)];
  for (const name of ["DISTRIBUTION.md", "COPYING.LGPLv2.1", "Copyright", "THIRD-PARTY-NOTICES.txt"]) {
    files[name] = resolved.notices[name];
  }
  files["source-report.json"] = resolved.sourceReportPath;
  files["source-receipt.json"] = resolved.receiptPath;

  if (Object.keys(receipt.files || {}).sort().join("\n") !== WINDOWS_PAYLOAD_NAMES.join("\n")) {
    throw new Error("Resolved Windows libmpv receipt does not list the exact provider payload.");
  }
  for (const name of WINDOWS_PAYLOAD_NAMES) {
    const source = files[name];
    regularFile(source, `Resolved Windows libmpv ${name}`);
    if (fileSha256(source) !== receipt.files[name]) {
      throw new Error(`Resolved Windows libmpv ${name} differs from its source receipt.`);
    }
  }
  for (const name of HEADER_NAMES) {
    files[`include/${name}`] = files[`include/mpv/${name}`];
  }
  return files;
}

function walk(root) {
  const files = [];
  const directories = [];
  const rootStat = fs.lstatSync(root, { throwIfNoEntry: false });
  if (!rootStat?.isDirectory() || rootStat.isSymbolicLink()) {
    throw new Error(`Windows libmpv stage is not a real directory: ${root}`);
  }
  function visit(directory, relative = "") {
    for (const entry of fs.readdirSync(directory, { withFileTypes: true })) {
      const name = relative ? `${relative}/${entry.name}` : entry.name;
      const absolute = path.join(directory, entry.name);
      const stat = fs.lstatSync(absolute);
      if (stat.isSymbolicLink()) throw new Error(`Windows libmpv stage contains a link: ${name}`);
      if (stat.isDirectory()) {
        directories.push(name);
        visit(absolute, name);
      } else if (stat.isFile()) {
        files.push(name);
      } else {
        throw new Error(`Windows libmpv stage contains a special file: ${name}`);
      }
    }
  }
  visit(root);
  return { files: files.sort(), directories: directories.sort() };
}

function isOwnedPreviousWindowsStage(directory) {
  try {
    const reportPath = path.join(directory, "source-report.json");
    const receiptPath = path.join(directory, "source-receipt.json");
    regularFile(reportPath, "Previous Windows libmpv source report");
    regularFile(receiptPath, "Previous Windows libmpv source receipt");
    const reportBytes = fs.readFileSync(reportPath);
    const report = JSON.parse(reportBytes.toString("utf8"));
    const receipt = JSON.parse(fs.readFileSync(receiptPath, "utf8"));
    if (!receipt || receipt.schema !== REPORT_SCHEMA || !/^\d+\.\d+\.\d+$/.test(receipt.version || "") ||
        receipt.release_tag !== `libmpv-${receipt.version}` ||
        receipt.report_url !== `https://github.com/BurntToasters/ffmpeg_osx-builder/releases/download/${receipt.release_tag}/libmpv-report.json` ||
        !/^[a-f0-9]{64}$/.test(receipt.report_sha256 || "") || sha256(reportBytes) !== receipt.report_sha256 ||
        !/^[a-f0-9]{40}$/.test(receipt.commit || "") || receipt.target !== "win-x64" ||
        receipt.archive_name !== "libmpv_win_x64.7z" || !/^[a-f0-9]{64}$/.test(receipt.archive_sha256 || "") ||
        !report?.success || report.version !== receipt.version || report.commit !== receipt.commit ||
        Object.keys(report.targets || {}).sort().join("\n") !== [...EXPECTED_TARGETS].sort().join("\n") ||
        report.targets?.["win-x64"]?.target !== "win-x64" || report.targets["win-x64"].status !== "success" ||
        report.targets["win-x64"].smoke !== "passed" || report.targets["win-x64"].sha256 !== receipt.archive_sha256 ||
        report.targets["win-x64"].archive !== "dist/libmpv_win_x64.7z" ||
        report.targets["win-x64"].expected_archive !== "dist/libmpv_win_x64.7z" ||
        Object.keys(receipt.files || {}).sort().join("\n") !== WINDOWS_PAYLOAD_NAMES.join("\n") ||
        Object.values(receipt.files).some((digest) => !/^[a-f0-9]{64}$/.test(digest))) {
      return false;
    }
    walk(directory);
    return true;
  } catch {
    return false;
  }
}

function samePath(left, right) {
  const normalizedLeft = path.resolve(left);
  const normalizedRight = path.resolve(right);
  return process.platform === "win32"
    ? normalizedLeft.toLowerCase() === normalizedRight.toLowerCase()
    : normalizedLeft === normalizedRight;
}

function isRecognizedLegacyWindowsSdk(directory, rootDir) {
  const expectedPath = path.join(rootDir, "build", "windows", "x64", "libmpv");
  if (!samePath(directory, expectedPath)) return false;
  try {
    const walked = walk(directory);
    const present = new Set(walked.files);
    const legacyCoreFiles = [
      "libmpv-2.dll",
      "libmpv.dll.a",
      "include/client.h",
      "include/render.h",
      "include/render_gl.h",
    ];
    return legacyCoreFiles.every((name) => present.has(name));
  } catch {
    return false;
  }
}

export function checkWindowsLibmpvDirectory(directory, resolved, { runtimeOnly = false, allowExtras = false } = {}) {
  const failures = [];
  let sources;
  try {
    sources = windowsLibmpvSourceFiles(resolved);
  } catch (error) {
    return { passed: false, failures: [error.message] };
  }
  const requiredNames = runtimeOnly ? [...WINDOWS_RUNTIME_FILES] : Object.keys(sources).sort();
  if (!runtimeOnly) {
    try {
      const walked = walk(directory);
      const expectedDirectories = ["include", "include/mpv"];
      const filesMatch = allowExtras
        ? requiredNames.every((name) => walked.files.includes(name))
        : walked.files.join("\n") === requiredNames.join("\n");
      const directoriesMatch = allowExtras
        ? expectedDirectories.every((name) => walked.directories.includes(name))
        : walked.directories.join("\n") === expectedDirectories.join("\n");
      if (!filesMatch) {
        failures.push("staged files differ from the verified Windows libmpv provider payload");
      }
      if (!directoriesMatch) {
        failures.push("staged directories differ from the verified Windows libmpv provider layout");
      }
    } catch (error) {
      failures.push(error.message);
    }
  }
  for (const name of requiredNames) {
    const filePath = path.join(directory, ...name.split("/"));
    try {
      regularFile(filePath, `Staged Windows libmpv ${name}`);
      if (fileSha256(filePath) !== fileSha256(sources[name])) {
        failures.push(`${name} SHA-256 mismatch against the pinned resolver result`);
      }
    } catch (error) {
      failures.push(error.message);
    }
  }
  return { passed: failures.length === 0, failures, files: requiredNames };
}

function waitForLock(milliseconds) {
  return new Promise((resolve) => setTimeout(resolve, milliseconds));
}

async function acquireStageLock(destination) {
  const lockPath = path.join(path.dirname(destination), `.${path.basename(destination)}.dacx-stage.lock`);
  const token = crypto.randomBytes(16).toString("hex");
  const deadline = Date.now() + STAGE_LOCK_WAIT_MS;
  while (true) {
    let descriptor;
    let created = false;
    try {
      descriptor = fs.openSync(lockPath, "wx", 0o600);
      created = true;
      fs.writeFileSync(descriptor, `${JSON.stringify({ pid: process.pid, token, destination })}\n`);
      fs.fsyncSync(descriptor);
      return () => {
        fs.closeSync(descriptor);
        try {
          const current = JSON.parse(fs.readFileSync(lockPath, "utf8"));
          if (current.token === token) fs.unlinkSync(lockPath);
        } catch (error) {
          if (error.code !== "ENOENT") throw error;
        }
      };
    } catch (error) {
      if (descriptor !== undefined) fs.closeSync(descriptor);
      if (created) fs.rmSync(lockPath, { force: true });
      if (error.code !== "EEXIST") throw error;
      if (Date.now() >= deadline) {
        let owner = "";
        try {
          const existing = JSON.parse(fs.readFileSync(lockPath, "utf8"));
          if (Number.isInteger(existing.pid)) owner = ` (lock owner PID ${existing.pid})`;
        } catch {
          // Report the lock path even if a concurrent process is still writing it.
        }
        throw new Error(`Timed out waiting for concurrent Windows libmpv staging${owner}: ${lockPath}. Remove it only after confirming its owner has exited.`);
      }
      await waitForLock(STAGE_LOCK_POLL_MS);
    }
  }
}

function existingDestinationKind(destination, resolved, rootDir) {
  const stat = fs.lstatSync(destination, { throwIfNoEntry: false });
  if (!stat) return "new";
  if (!stat.isDirectory() || stat.isSymbolicLink()) {
    throw new Error(`Refusing to stage Windows libmpv over a non-directory or linked path: ${destination}`);
  }
  const entries = walk(destination);
  if (entries.files.length === 0 && entries.directories.length === 0) return "empty";
  if (checkWindowsLibmpvDirectory(destination, resolved, { allowExtras: true }).passed) return "current";
  if (isOwnedPreviousWindowsStage(destination)) return "owned-previous";
  if (isRecognizedLegacyWindowsSdk(destination, rootDir)) return "legacy-sdk";
  throw new Error(`Refusing to replace unrelated Windows libmpv destination contents: ${destination}`);
}

function ensureDestinationParent(destination, relativePath) {
  const parts = relativePath.split("/");
  let current = destination;
  for (const part of parts.slice(0, -1)) {
    current = path.join(current, part);
    const stat = fs.lstatSync(current, { throwIfNoEntry: false });
    if (!stat) {
      fs.mkdirSync(current);
    } else if (!stat.isDirectory() || stat.isSymbolicLink()) {
      throw new Error(`Refusing to stage through a non-directory or linked path: ${current}`);
    }
  }
}

function atomicInstallFile(source, destination) {
  const temporary = `${destination}.dacx-stage-${process.pid}-${crypto.randomBytes(6).toString("hex")}`;
  fs.copyFileSync(source, temporary, fs.constants.COPYFILE_EXCL);
  try {
    try {
      fs.renameSync(temporary, destination);
    } catch (error) {
      const existing = fs.lstatSync(destination, { throwIfNoEntry: false });
      if (!existing?.isFile() || existing.isSymbolicLink()) throw error;
      const displaced = `${destination}.dacx-old-${process.pid}-${crypto.randomBytes(6).toString("hex")}`;
      fs.renameSync(destination, displaced);
      try {
        fs.renameSync(temporary, destination);
      } catch (replaceError) {
        if (!fs.existsSync(destination)) fs.renameSync(displaced, destination);
        throw replaceError;
      }
      fs.rmSync(displaced, { force: true });
    }
  } finally {
    fs.rmSync(temporary, { force: true });
  }
}

async function publishStage(staging, destination, resolved, rootDir) {
  const releaseLock = await acquireStageLock(destination);
  let backupDirectory;
  let changes = [];
  try {
    const kind = existingDestinationKind(destination, resolved, rootDir);
    if (kind === "current") return { directory: destination, reused: true };
    if (kind === "new" || kind === "empty") fs.mkdirSync(destination, { recursive: true });

    const backupParent = path.dirname(destination);
    backupDirectory = fs.mkdtempSync(path.join(backupParent, `.${path.basename(destination)}.backup-`));
    const stagedTree = walk(staging);
    for (const relative of stagedTree.files) {
      const source = path.join(staging, ...relative.split("/"));
      const target = path.join(destination, ...relative.split("/"));
      ensureDestinationParent(destination, relative);
      const existing = fs.lstatSync(target, { throwIfNoEntry: false });
      if (existing && (!existing.isFile() || existing.isSymbolicLink())) {
        throw new Error(`Refusing to replace a non-file or linked Windows libmpv output: ${target}`);
      }
      let previousPath = null;
      if (existing) {
        previousPath = path.join(backupDirectory, ...relative.split("/"));
        fs.mkdirSync(path.dirname(previousPath), { recursive: true });
        fs.copyFileSync(target, previousPath, fs.constants.COPYFILE_EXCL);
      }
      changes.push({ target, previousPath });
      atomicInstallFile(source, target);
    }

    const finalCheck = checkWindowsLibmpvDirectory(destination, resolved, { allowExtras: true });
    if (!finalCheck.passed) throw new Error(finalCheck.failures.join("\n"));
    fs.rmSync(backupDirectory, { recursive: true, force: true });
    backupDirectory = null;
    return { directory: destination, reused: false, migrated: kind === "legacy-sdk" || kind === "owned-previous" };
  } catch (error) {
    const recoveryFailures = [];
    for (const change of changes.reverse()) {
      try {
        if (change.previousPath && fs.existsSync(change.previousPath)) {
          atomicInstallFile(change.previousPath, change.target);
        } else {
          fs.rmSync(change.target, { force: true });
        }
      } catch (restoreError) {
        recoveryFailures.push(`${change.target}: ${restoreError.message}`);
      }
    }
    if (recoveryFailures.length > 0) {
      throw new Error(`${error.message}; prior files remain in ${backupDirectory}: ${recoveryFailures.join("; ")}`);
    }
    if (backupDirectory) fs.rmSync(backupDirectory, { recursive: true, force: true });
    throw error;
  } finally {
    releaseLock();
  }
}

export async function stageResolvedWindowsLibmpv(destination, resolved, { rootDir = ROOT } = {}) {
  const files = windowsLibmpvSourceFiles(resolved);
  const absoluteDestination = path.resolve(destination);
  const parent = path.dirname(absoluteDestination);
  fs.mkdirSync(parent, { recursive: true });
  const staging = fs.mkdtempSync(path.join(parent, `.${path.basename(absoluteDestination)}.stage-`));
  try {
    for (const [relative, source] of Object.entries(files)) {
      const target = path.join(staging, ...relative.split("/"));
      fs.mkdirSync(path.dirname(target), { recursive: true });
      fs.copyFileSync(source, target, fs.constants.COPYFILE_EXCL);
    }
    const stagedCheck = checkWindowsLibmpvDirectory(staging, resolved);
    if (!stagedCheck.passed) throw new Error(stagedCheck.failures.join("\n"));
    return await publishStage(staging, absoluteDestination, resolved, path.resolve(rootDir));
  } finally {
    fs.rmSync(staging, { recursive: true, force: true });
  }
}

function parseArgs(argv) {
  const options = { destination: null, help: false };
  for (let index = 0; index < argv.length; index += 1) {
    if (argv[index] === "--help" || argv[index] === "-h") {
      options.help = true;
      continue;
    }
    if (argv[index] === "--destination") {
      const value = argv[index + 1];
      if (!value || value.startsWith("--")) throw new Error("--destination requires a directory path.");
      options.destination = path.resolve(value);
      index += 1;
      continue;
    }
    throw new Error(`Unknown argument: ${argv[index]}`);
  }
  if (!options.help && !options.destination) throw new Error("--destination is required.");
  return options;
}

async function main(argv = process.argv.slice(2)) {
  const options = parseArgs(argv);
  if (options.help) {
    console.log("Usage: node scripts/stage-windows-libmpv.js --destination <directory>");
    console.log("Resolve and stage the verified win-x64 libmpv DLL, import library, headers, notices, report, and receipt.");
    console.log("Download help: npm run get:libmpv:win");
    return;
  }
  const resolved = await resolveLibmpvFiles("win-x64", { rootDir: ROOT });
  const staged = await stageResolvedWindowsLibmpv(options.destination, resolved);
  console.log(`Staged verified libmpv ${resolved.version} win-x64 at ${staged.directory}`);
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main().catch((error) => {
    console.error(`Windows libmpv staging failed: ${error.message}`);
    process.exitCode = 1;
  });
}
