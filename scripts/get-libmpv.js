#!/usr/bin/env node

import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { isDirectExecution } from "./direct-execution.js";

const ROOT = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const REPORT_LIMIT = 8 * 1024 * 1024;
const ARCHIVE_LIMIT = 2 * 1024 * 1024 * 1024;
const DOWNLOAD_TIMEOUT_MS = 5 * 60 * 1000;
const REPORT_SCHEMA = "dacx.libmpv.source-receipt.v1";
const MANIFEST_SCHEMA = "dacx.libmpv.checksums.v1";
const INSTALL_SEGMENTS = Object.freeze(["resources", "libmpv"]);
const MANIFEST_LABEL = "resources/libmpv/checksums.json";
const INTEGRITY_PREFIX = "Installed libmpv integrity failure:";

const TARGETS = Object.freeze({
  "macos-arm64": Object.freeze({ id: "macos-arm64", os: "macos", arch: "arm64", archive: "libmpv_macOS_arm64.7z", library: "libmpv.2.dylib" }),
  "macos-x64": Object.freeze({ id: "macos-x64", os: "macos", arch: "x64", archive: "libmpv_macOS_x64.7z", library: "libmpv.2.dylib" }),
  "linux-arm64": Object.freeze({ id: "linux-arm64", os: "linux", arch: "arm64", archive: "libmpv_linux_arm64.7z", library: "libmpv.so.2" }),
  "linux-x64": Object.freeze({ id: "linux-x64", os: "linux", arch: "x64", archive: "libmpv_linux_x64.7z", library: "libmpv.so.2" }),
  "win-arm64": Object.freeze({ id: "win-arm64", os: "win", arch: "arm64", archive: "libmpv_win_arm64.7z", library: "libmpv-2.dll" }),
  "win-x64": Object.freeze({ id: "win-x64", os: "win", arch: "x64", archive: "libmpv_win_x64.7z", library: "libmpv-2.dll" }),
});

export const EXPECTED_TARGETS = Object.freeze(Object.keys(TARGETS));

export function defaultTargetsForPlatform(platform = process.platform) {
  if (platform === "darwin") return ["macos-arm64", "macos-x64"];
  if (platform === "win32") return ["win-x64"];
  if (platform === "linux") return ["linux-x64"];
  throw new Error(`No libmpv default targets are configured for host platform '${platform}'.`);
}

export const DEFAULT_TARGETS = Object.freeze(defaultTargetsForPlatform());

const HEADERS = Object.freeze([
  "include/mpv/client.h",
  "include/mpv/render.h",
  "include/mpv/render_gl.h",
  "include/mpv/render_d3d11.h",
  "include/mpv/stream_cb.h",
]);
const LEGAL_FILES = Object.freeze([
  "DISTRIBUTION.md",
  "COPYING.LGPLv2.1",
  "Copyright",
  "THIRD-PARTY-NOTICES.txt",
]);
const ALLOWED_DIRECTORIES = new Set(["include", "include/mpv"]);

function sha256(bytes) {
  return crypto.createHash("sha256").update(bytes).digest("hex");
}

function sha256File(filePath) {
  return new Promise((resolve, reject) => {
    const hash = crypto.createHash("sha256");
    const stream = fs.createReadStream(filePath);
    stream.on("error", reject);
    stream.on("data", (chunk) => hash.update(chunk));
    stream.on("end", () => resolve(hash.digest("hex")));
  });
}

function isSha256(value) {
  return typeof value === "string" && /^[a-f0-9]{64}$/.test(value);
}

function hasOwn(object, key) {
  return Object.prototype.hasOwnProperty.call(object, key);
}

function plainObject(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function expectedArchivePath(target) {
  return `dist/${TARGETS[target].archive}`;
}

function requiredFiles(target) {
  return [TARGETS[target].library, ...HEADERS, ...LEGAL_FILES,
    ...(TARGETS[target].os === "win" ? ["libmpv.dll.a"] : [])];
}

function repoRoot(options = {}) {
  return path.resolve(options.rootDir || ROOT);
}

function readPin(rootDir) {
  const pinPath = path.join(rootDir, ".libmpv");
  let pin;
  try {
    pin = JSON.parse(fs.readFileSync(pinPath, "utf8"));
  } catch (error) {
    throw new Error(`Unable to read .libmpv pin: ${error.message}`);
  }
  if (!plainObject(pin)) throw new Error("Invalid .libmpv pin: expected a JSON object.");
  const expectedKeys = ["release_tag", "report_sha256", "report_url", "version"];
  if (Object.keys(pin).sort().join("\n") !== expectedKeys.join("\n")) {
    throw new Error("Invalid .libmpv pin: fields must be version, release_tag, report_url, and report_sha256.");
  }
  if (typeof pin.version !== "string" || !/^\d+\.\d+\.\d+$/.test(pin.version)) {
    throw new Error("Invalid .libmpv pin: version must be a stable x.y.z value.");
  }
  const releaseTag = `libmpv-${pin.version}`;
  if (pin.release_tag !== releaseTag) {
    throw new Error(`Invalid .libmpv pin: release_tag must be ${releaseTag}.`);
  }
  const expectedUrl = `https://github.com/BurntToasters/ffmpeg_osx-builder/releases/download/${releaseTag}/libmpv-report.json`;
  if (pin.report_url !== expectedUrl) {
    throw new Error(`Invalid .libmpv pin: report_url must be ${expectedUrl}.`);
  }
  if (pin.report_sha256 === "PENDING_PUBLICATION") {
    throw new Error("libmpv report SHA-256 is pending publication; refusing network access.");
  }
  if (!isSha256(pin.report_sha256)) {
    throw new Error("Invalid .libmpv pin: report_sha256 must be a lowercase SHA-256 digest.");
  }
  return { version: pin.version, releaseTag, reportUrl: pin.report_url, reportSha256: pin.report_sha256 };
}

function invalidReport(message) {
  throw new Error(`Invalid libmpv release report: ${message}`);
}

function validateReport(report, pin) {
  if (!plainObject(report)) invalidReport("expected a JSON object.");
  if (report.version !== pin.version) invalidReport(`version must be ${pin.version}.`);
  if (typeof report.commit !== "string" || !/^[a-f0-9]{40}$/.test(report.commit)) {
    invalidReport("commit must be a 40-character lowercase Git commit hash.");
  }
  if (typeof report.started_at !== "string" || Number.isNaN(Date.parse(report.started_at)) ||
      typeof report.finished_at !== "string" || Number.isNaN(Date.parse(report.finished_at))) {
    invalidReport("started_at and finished_at must be timestamps.");
  }
  if (report.success !== true) invalidReport("success must be true.");
  if (!plainObject(report.targets)) invalidReport("targets must be an object.");
  const actualTargets = Object.keys(report.targets).sort();
  const expectedTargets = [...EXPECTED_TARGETS].sort();
  if (actualTargets.join("\n") !== expectedTargets.join("\n")) {
    invalidReport("targets must contain exactly the six published targets.");
  }
  for (const target of EXPECTED_TARGETS) {
    const state = report.targets[target];
    if (!plainObject(state) || state.target !== target) invalidReport(`${target} target identity is invalid.`);
    if (state.status !== "success") invalidReport(`${target} status must be success.`);
    if (state.smoke !== "passed") invalidReport(`${target} smoke status must be passed.`);
    if (!Number.isFinite(state.duration_ms) || state.duration_ms < 0) invalidReport(`${target} duration_ms is invalid.`);
    const archivePath = expectedArchivePath(target);
    if (state.archive !== archivePath || state.expected_archive !== archivePath) {
      invalidReport(`${target} archive must be exactly ${archivePath}.`);
    }
    if (!isSha256(state.sha256)) invalidReport(`${target} sha256 must be a lowercase SHA-256 digest.`);
  }
  return report;
}

function parseReleaseReport(bytes, pin) {
  let report;
  try {
    report = JSON.parse(bytes.toString("utf8"));
  } catch (error) {
    invalidReport(`JSON could not be parsed (${error.message}).`);
  }
  return validateReport(report, pin);
}

function validateFinalUrl(response, requestedUrl) {
  const finalUrl = response.url || requestedUrl;
  let parsed;
  try {
    parsed = new URL(finalUrl);
  } catch {
    throw new Error("Download returned an invalid final URL.");
  }
  if (parsed.protocol !== "https:" || parsed.username || parsed.password) {
    throw new Error("Download redirected away from HTTPS; refusing the response.");
  }
}

async function* responseChunks(response) {
  if (response.body?.getReader) {
    const reader = response.body.getReader();
    try {
      while (true) {
        const { value, done } = await reader.read();
        if (done) return;
        if (value?.byteLength) yield Buffer.from(value);
      }
    } finally {
      reader.releaseLock?.();
    }
    return;
  }
  if (response.body?.[Symbol.asyncIterator]) {
    for await (const chunk of response.body) yield Buffer.from(chunk);
    return;
  }
  if (typeof response.arrayBuffer === "function") {
    yield Buffer.from(await response.arrayBuffer());
    return;
  }
  throw new Error("Download response has no readable body.");
}

function writeAll(fd, buffer) {
  let offset = 0;
  while (offset < buffer.length) offset += fs.writeSync(fd, buffer, offset, buffer.length - offset);
}

async function downloadToTemp(url, destination, { expectedSha256, maxBytes, fetchImpl }) {
  fs.mkdirSync(path.dirname(destination), { recursive: true });
  let response;
  try {
    response = await fetchImpl(url, {
      redirect: "follow",
      signal: AbortSignal.timeout(DOWNLOAD_TIMEOUT_MS),
    });
  } catch (error) {
    throw new Error(`Download failed for ${url}: ${error.message}`);
  }
  if (!response?.ok) throw new Error(`Download failed for ${url}: HTTP ${response?.status ?? "unknown"}.`);
  validateFinalUrl(response, url);
  const lengthHeader = response.headers?.get?.("content-length");
  if (lengthHeader && Number(lengthHeader) > maxBytes) {
    throw new Error(`Download exceeds the ${maxBytes}-byte safety limit.`);
  }
  const temporary = path.join(path.dirname(destination), `.${path.basename(destination)}.download-${process.pid}-${crypto.randomBytes(6).toString("hex")}`);
  const fd = fs.openSync(temporary, "wx", 0o600);
  const digest = crypto.createHash("sha256");
  let size = 0;
  try {
    for await (const chunk of responseChunks(response)) {
      size += chunk.length;
      if (size > maxBytes) throw new Error(`Download exceeds the ${maxBytes}-byte safety limit.`);
      writeAll(fd, chunk);
      digest.update(chunk);
    }
    if (size === 0) throw new Error("Download returned an empty response.");
    fs.fsyncSync(fd);
  } catch (error) {
    fs.closeSync(fd);
    fs.rmSync(temporary, { force: true });
    throw error;
  }
  fs.closeSync(fd);
  const actual = digest.digest("hex");
  if (expectedSha256 && actual !== expectedSha256) {
    fs.rmSync(temporary, { force: true });
    throw new Error(`SHA-256 mismatch for ${path.basename(destination)} (expected ${expectedSha256}, got ${actual}).`);
  }
  return { file: temporary, sha256: actual };
}

function assertRegularFile(filePath, description) {
  const stat = fs.lstatSync(filePath, { throwIfNoEntry: false });
  if (!stat?.isFile() || stat.isSymbolicLink() || stat.size <= 0) {
    throw new Error(`${description} is missing, empty, or not a regular file: ${filePath}`);
  }
  return stat;
}

/** PATH names first, then the default install locations a fresh builder has. */
export function sevenZipCandidates(platform = process.platform, env = process.env) {
  if (platform === "win32") {
    const candidates = ["7z.exe", "7zz.exe", "7za.exe", "7z", "7zz", "7za"];
    // winget and the 7-Zip installer do not add 7z.exe to PATH.
    for (const base of [env.ProgramFiles, env.ProgramW6432, env["ProgramFiles(x86)"]]) {
      const installed = base ? path.win32.join(base, "7-Zip", "7z.exe") : null;
      if (installed && !candidates.includes(installed)) candidates.push(installed);
    }
    return candidates;
  }
  const candidates = ["7zz", "7z", "7za"];
  if (platform === "darwin") {
    // Xcode and GUI-launched builds do not inherit the Homebrew PATH.
    for (const bin of ["/opt/homebrew/bin", "/usr/local/bin"]) {
      candidates.push(`${bin}/7zz`, `${bin}/7z`);
    }
  }
  return candidates;
}

export function sevenZipInstallHint(platform = process.platform) {
  if (platform === "win32") return "winget install --id 7zip.7zip -e (or npm run setup:win)";
  if (platform === "darwin") return "brew install sevenzip (or npm run setup:mac)";
  return "sudo apt-get install -y 7zip (or npm run setup:linux)";
}

export function sevenZipExecutable() {
  for (const candidate of sevenZipCandidates()) {
    const result = spawnSync(candidate, ["--help"], {
      encoding: "utf8",
      windowsHide: true,
      timeout: 15_000,
      maxBuffer: 1024 * 1024,
    });
    if (!result.error && (result.status === 0 || result.status === 1)) return candidate;
  }
  throw new Error(`7-Zip CLI is required to extract libmpv archives. Install it with: ${sevenZipInstallHint()}`);
}

function runSevenZip(command, args, cwd) {
  const result = spawnSync(command, args, {
    cwd,
    encoding: "utf8",
    windowsHide: true,
    timeout: 5 * 60 * 1000,
    maxBuffer: 16 * 1024 * 1024,
  });
  if (result.error) throw new Error(`7-Zip ${args[0]} failed: ${result.error.message}`);
  if (result.status !== 0) {
    const detail = (result.stderr || result.stdout || "").trim().slice(-2000);
    throw new Error(`7-Zip ${args[0]} failed with status ${result.status ?? result.signal}${detail ? `: ${detail}` : ""}`);
  }
  return result.stdout || "";
}

export function parseSevenZipListing(output, platform = process.platform) {
  const entries = [];
  for (const block of output.split(/\r?\n\s*\r?\n/)) {
    const pathMatch = block.match(/^Path = (.*)$/m);
    if (!pathMatch) continue;
    const fields = Object.fromEntries(block.split(/\r?\n/).map((line) => {
      const index = line.indexOf(" = ");
      return index < 0 ? [line, ""] : [line.slice(0, index), line.slice(index + 3)];
    }));
    const attributes = fields["Attributes"] || "";
    const hasDirectoryAttribute = attributes === "D" || /(^|\s)D(\s|$)/.test(attributes);
    let type = fields["Folder"] === "+" || hasDirectoryAttribute ? "directory" : "file";
    if (fields["Symbolic Link"] || fields["Hard Link"] || fields["Alternate Stream"] || fields["Reparse Point"]) {
      type = "link";
    }
    const posixMode = fields["Posix Attributes"];
    if (posixMode && /^[0-7]+$/.test(posixMode) && (parseInt(posixMode, 8) & 0o170000) === 0o120000) {
      type = "link";
    }
    const listedPath = platform === "win32" ? pathMatch[1].replaceAll("\\", "/") : pathMatch[1];
    entries.push({ path: listedPath, type });
  }
  return entries;
}

function createArchiveTools() {
  let executable;
  return {
    list(archivePath) {
      executable ??= sevenZipExecutable();
      const output = runSevenZip(executable, ["l", "-slt", "-ba", archivePath], ROOT);
      return parseSevenZipListing(output);
    },
    extract(archivePath, destination) {
      executable ??= sevenZipExecutable();
      runSevenZip(executable, ["x", "-y", "-bd", archivePath], destination);
    },
  };
}

function validateArchiveEntries(entries, target) {
  if (!Array.isArray(entries) || entries.length === 0) {
    throw new Error("Unsafe or unexpected archive listing: no entries were found.");
  }
  const files = new Set(requiredFiles(target));
  const seen = new Set();
  for (const entry of entries) {
    const name = entry?.path;
    const type = entry?.type;
    const unsafe = typeof name !== "string" || name.length === 0 || name.includes("\0") ||
      name.includes("\\") || name.startsWith("/") || /^[a-z]:/i.test(name) ||
      path.posix.normalize(name) !== name || name.split("/").some((part) => part === "" || part === "." || part === "..");
    if (unsafe || (type !== "file" && type !== "directory")) {
      throw new Error(`Unsafe or unexpected archive entry: ${String(name)} (${String(type)}).`);
    }
    const folded = name.toLowerCase();
    if (seen.has(folded)) throw new Error(`Unsafe or unexpected archive entry: duplicate path ${name}.`);
    seen.add(folded);
    if (type === "file" && !files.has(name)) {
      throw new Error(`Unsafe or unexpected archive entry: ${name}.`);
    }
    if (type === "directory" && !ALLOWED_DIRECTORIES.has(name)) {
      throw new Error(`Unsafe or unexpected archive directory: ${name}.`);
    }
  }
  for (const file of files) {
    if (!entries.some((entry) => entry.path === file && entry.type === "file")) {
      throw new Error(`Missing required archive file: ${file}.`);
    }
  }
}

function walkExtractedTree(root) {
  const files = [];
  const directories = [];
  const rootStat = fs.lstatSync(root, { throwIfNoEntry: false });
  if (!rootStat?.isDirectory() || rootStat.isSymbolicLink()) {
    throw new Error(`Installed libmpv integrity failure: extraction root is not a real directory (${root}).`);
  }
  function walk(directory, relative = "") {
    for (const entry of fs.readdirSync(directory, { withFileTypes: true })) {
      const name = relative ? `${relative}/${entry.name}` : entry.name;
      if (name.includes("\\") || name.includes("\0")) {
        throw new Error(`Installed libmpv integrity failure: unsafe path ${name}.`);
      }
      const absolute = path.join(directory, entry.name);
      const stat = fs.lstatSync(absolute);
      if (stat.isSymbolicLink()) throw new Error(`Installed libmpv integrity failure: link found at ${name}.`);
      if (stat.isDirectory()) {
        directories.push(name);
        walk(absolute, name);
      } else if (stat.isFile()) {
        if (stat.size <= 0) throw new Error(`Installed libmpv integrity failure: empty file ${name}.`);
        files.push(name);
      } else {
        throw new Error(`Installed libmpv integrity failure: special file ${name}.`);
      }
    }
  }
  walk(root);
  return { files: files.sort(), directories: directories.sort() };
}

async function inspectExtractedTree(filesDir, target) {
  const walked = walkExtractedTree(filesDir);
  const expectedFiles = requiredFiles(target).sort();
  const expectedDirectories = [...ALLOWED_DIRECTORIES].sort();
  if (walked.files.join("\n") !== expectedFiles.join("\n") ||
      walked.directories.join("\n") !== expectedDirectories.join("\n")) {
    throw new Error("Installed libmpv integrity failure: extracted files or directories do not match the archive contract.");
  }
  const hashes = {};
  for (const name of expectedFiles) hashes[name] = await sha256File(path.join(filesDir, ...name.split("/")));
  return hashes;
}

function installRoot(rootDir) {
  return path.join(rootDir, ...INSTALL_SEGMENTS);
}

function installRelativePath(target) {
  return [...INSTALL_SEGMENTS, TARGETS[target].os, TARGETS[target].arch].join("/");
}

/** Tracked per-file checksums for the pinned release (the trust anchor for installed files). */
export function checksumsPath(rootDir = ROOT) {
  return path.join(installRoot(rootDir), "checksums.json");
}

function treePaths(rootDir, target) {
  const treeDir = path.join(installRoot(rootDir), TARGETS[target].os, TARGETS[target].arch);
  return {
    treeDir,
    filesDir: path.join(treeDir, "files"),
    sourceReportPath: path.join(treeDir, "source-report.json"),
    receiptPath: path.join(treeDir, "source-receipt.json"),
  };
}

function targetFilesApi(target, filesDir) {
  const libraryPath = path.join(filesDir, TARGETS[target].library);
  const includeDir = path.join(filesDir, "include", "mpv");
  const headers = Object.fromEntries(HEADERS.map((name) => [path.basename(name, ".h"), path.join(filesDir, ...name.split("/"))]));
  const notices = Object.fromEntries(LEGAL_FILES.map((name) => [name, path.join(filesDir, name)]));
  const noticePaths = Object.values(notices);
  const importLibraryPath = TARGETS[target].os === "win" ? path.join(filesDir, "libmpv.dll.a") : null;
  return {
    target,
    directory: filesDir,
    libraryPath,
    includeDir,
    headers,
    importLibraryPath,
    notices,
    noticePaths,
    noticePath: notices["THIRD-PARTY-NOTICES.txt"],
  };
}

function invalidManifest(message) {
  throw new Error(`Invalid ${MANIFEST_LABEL}: ${message} Run 'npm run get:libmpv:update' to regenerate it.`);
}

function validateManifestTarget(target, entry) {
  if (!hasOwn(TARGETS, target)) invalidManifest(`unknown target '${target}'.`);
  if (!plainObject(entry) || entry.archive !== TARGETS[target].archive || !isSha256(entry.archive_sha256) ||
      entry.path !== installRelativePath(target) || !plainObject(entry.files)) {
    invalidManifest(`${target} entry is malformed.`);
  }
  const expected = [...requiredFiles(target)].sort();
  const actual = Object.keys(entry.files).sort();
  if (actual.join("\n") !== expected.join("\n") || actual.some((name) => !isSha256(entry.files[name]))) {
    invalidManifest(`${target} file checksums do not match the archive contract.`);
  }
}

/** Build the tracked manifest from a pin, the report commit, and per-target archive/file digests. */
export function buildChecksumsManifest({ pin, commit, targets }) {
  const manifest = {
    schema: MANIFEST_SCHEMA,
    version: pin.version,
    release_tag: pin.releaseTag ?? pin.release_tag,
    report_sha256: pin.reportSha256 ?? pin.report_sha256,
    commit,
    targets: {},
  };
  for (const target of EXPECTED_TARGETS) {
    if (!hasOwn(targets, target)) continue;
    const files = {};
    for (const name of Object.keys(targets[target].files).sort()) files[name] = targets[target].files[name];
    manifest.targets[target] = {
      archive: TARGETS[target].archive,
      archive_sha256: targets[target].archiveSha256,
      path: installRelativePath(target),
      files,
    };
  }
  return manifest;
}

/** Read the tracked manifest. A missing file is null; a damaged or stale one fails closed. */
export function loadChecksums(rootDir, pin) {
  const manifestPath = checksumsPath(rootDir);
  const stat = fs.lstatSync(manifestPath, { throwIfNoEntry: false });
  if (!stat) return null;
  if (!stat.isFile() || stat.isSymbolicLink()) invalidManifest("it is not a regular file.");
  let manifest;
  try {
    manifest = JSON.parse(fs.readFileSync(manifestPath, "utf8"));
  } catch (error) {
    invalidManifest(`JSON could not be parsed (${error.message}).`);
  }
  if (!plainObject(manifest) || manifest.schema !== MANIFEST_SCHEMA) invalidManifest(`schema must be ${MANIFEST_SCHEMA}.`);
  if (typeof manifest.commit !== "string" || !/^[a-f0-9]{40}$/.test(manifest.commit)) invalidManifest("commit is malformed.");
  if (!plainObject(manifest.targets)) invalidManifest("targets must be an object.");
  for (const [target, entry] of Object.entries(manifest.targets)) validateManifestTarget(target, entry);
  if (pin && (manifest.version !== pin.version || manifest.release_tag !== pin.releaseTag ||
      manifest.report_sha256 !== pin.reportSha256)) {
    invalidManifest(`it describes ${manifest.release_tag} (${manifest.report_sha256}) but .libmpv pins ${pin.releaseTag} (${pin.reportSha256}).`);
  }
  return manifest;
}

function manifestEntry(manifest, target) {
  const entry = manifest?.targets?.[target];
  if (!entry) {
    throw new Error(`${MANIFEST_LABEL} has no checksums for ${target}. Run 'npm run get:libmpv:update' to add them.`);
  }
  return entry;
}

function validateReceipt(receipt, pin, commit, target, archiveSha256) {
  if (!plainObject(receipt) || receipt.schema !== REPORT_SCHEMA || receipt.version !== pin.version ||
      receipt.release_tag !== pin.releaseTag || receipt.report_url !== pin.reportUrl ||
      receipt.report_sha256 !== pin.reportSha256 || receipt.commit !== commit ||
      receipt.target !== target || receipt.archive_name !== TARGETS[target].archive ||
      receipt.archive_sha256 !== archiveSha256 || !plainObject(receipt.files)) {
    throw new Error("source receipt does not match the pinned release");
  }
  const expected = [...requiredFiles(target)].sort();
  const actual = Object.keys(receipt.files).sort();
  if (actual.join("\n") !== expected.join("\n") || actual.some((name) => !isSha256(receipt.files[name]))) {
    throw new Error("source receipt file manifest is invalid");
  }
}

/**
 * Verify an installed target against .libmpv and the tracked manifest. Needs no
 * network and no 7-Zip. Returns false when nothing is installed.
 */
async function verifyInstalled(paths, pin, manifest, target) {
  const treeStat = fs.lstatSync(paths.treeDir, { throwIfNoEntry: false });
  if (!treeStat) return false;
  try {
    if (!treeStat.isDirectory() || treeStat.isSymbolicLink()) throw new Error("install entry is not a directory");
    const entry = manifestEntry(manifest, target);
    assertRegularFile(paths.sourceReportPath, "Installed source report");
    assertRegularFile(paths.receiptPath, "Installed source receipt");
    const retainedReport = fs.readFileSync(paths.sourceReportPath);
    if (sha256(retainedReport) !== pin.reportSha256) throw new Error("source report digest differs from the pin");
    const report = parseReleaseReport(retainedReport, pin);
    if (report.commit !== manifest.commit) throw new Error("source report commit differs from checksums.json");
    validateReceipt(JSON.parse(fs.readFileSync(paths.receiptPath, "utf8")), pin, manifest.commit, target, entry.archive_sha256);
    const hashes = await inspectExtractedTree(paths.filesDir, target);
    for (const [name, digest] of Object.entries(entry.files)) {
      if (hashes[name] !== digest) throw new Error(`file digest differs from checksums.json for ${name}`);
    }
    return true;
  } catch (error) {
    if (error.message.startsWith(INTEGRITY_PREFIX)) throw error;
    throw new Error(`${INTEGRITY_PREFIX} ${installRelativePath(target)}: ${error.message}`);
  }
}

async function fetchReport(context, pin, workDir, { pinned = true } = {}) {
  let downloaded;
  try {
    downloaded = await downloadToTemp(pin.reportUrl, path.join(workDir, "libmpv-report.json"), {
      expectedSha256: pinned ? pin.reportSha256 : undefined,
      maxBytes: REPORT_LIMIT,
      fetchImpl: context.fetchImpl,
    });
  } catch (error) {
    if (error.message.startsWith("SHA-256 mismatch")) throw new Error(`Report SHA-256 mismatch: ${error.message}`);
    throw error;
  }
  const reportBytes = fs.readFileSync(downloaded.file);
  const effectivePin = pinned ? pin : { ...pin, reportSha256: downloaded.sha256 };
  return { pin: effectivePin, report: parseReleaseReport(reportBytes, effectivePin), reportBytes };
}

/**
 * Download, verify, and extract one target into a staging directory beside its
 * install location. Nothing under the install location changes here.
 */
async function stageTarget(context, source, target, workDir) {
  const archiveSha256 = source.report.targets[target].sha256;
  let archive;
  try {
    archive = await downloadToTemp(new URL(TARGETS[target].archive, source.pin.reportUrl).href,
      path.join(workDir, TARGETS[target].archive), {
        expectedSha256: archiveSha256,
        maxBytes: ARCHIVE_LIMIT,
        fetchImpl: context.fetchImpl,
      });
  } catch (error) {
    if (error.message.startsWith("SHA-256 mismatch")) throw new Error(`Archive SHA-256 mismatch: ${error.message}`);
    throw error;
  }
  const paths = treePaths(context.rootDir, target);
  const parent = path.dirname(paths.treeDir);
  fs.mkdirSync(parent, { recursive: true });
  const staging = fs.mkdtempSync(path.join(parent, `.stage-${TARGETS[target].arch}-`));
  try {
    const filesDir = path.join(staging, "files");
    fs.mkdirSync(filesDir);
    const archiveTools = context.archiveTools || createArchiveTools();
    validateArchiveEntries(await archiveTools.list(archive.file), target);
    await archiveTools.extract(archive.file, filesDir);
    const fileHashes = await inspectExtractedTree(filesDir, target);
    fs.writeFileSync(path.join(staging, "source-report.json"), source.reportBytes, { flag: "wx", mode: 0o600 });
    const receipt = {
      schema: REPORT_SCHEMA,
      version: source.pin.version,
      release_tag: source.pin.releaseTag,
      report_url: source.pin.reportUrl,
      report_sha256: source.pin.reportSha256,
      commit: source.report.commit,
      target,
      archive_name: TARGETS[target].archive,
      archive_sha256: archiveSha256,
      files: fileHashes,
    };
    fs.writeFileSync(path.join(staging, "source-receipt.json"), `${JSON.stringify(receipt, null, 2)}\n`, { flag: "wx", mode: 0o600 });
    return { target, staging, treeDir: paths.treeDir, archiveSha256, files: fileHashes };
  } catch (error) {
    fs.rmSync(staging, { recursive: true, force: true });
    throw error;
  } finally {
    fs.rmSync(archive.file, { force: true });
  }
}

/** Swap staged trees into place. Any failure restores every previous install. */
function commitStages(stages, afterSwap = () => {}) {
  const tag = `${process.pid}-${crypto.randomBytes(5).toString("hex")}`;
  const swapped = [];
  try {
    for (const stage of stages) {
      const previous = fs.lstatSync(stage.treeDir, { throwIfNoEntry: false })
        ? path.join(path.dirname(stage.treeDir), `.old-${path.basename(stage.treeDir)}-${tag}`)
        : null;
      if (previous) fs.renameSync(stage.treeDir, previous);
      swapped.push({ stage, previous });
      fs.renameSync(stage.staging, stage.treeDir);
    }
    afterSwap();
  } catch (error) {
    for (const { stage, previous } of swapped.reverse()) {
      try {
        if (!fs.existsSync(stage.staging)) fs.rmSync(stage.treeDir, { recursive: true, force: true });
        if (previous && !fs.existsSync(stage.treeDir)) fs.renameSync(previous, stage.treeDir);
      } catch {
        // Keep restoring the remaining targets.
      }
    }
    throw error;
  } finally {
    for (const stage of stages) fs.rmSync(stage.staging, { recursive: true, force: true });
  }
  for (const { previous } of swapped) {
    if (previous) fs.rmSync(previous, { recursive: true, force: true });
  }
}

async function installTarget(context, pin, manifest, target) {
  const entry = manifestEntry(manifest, target);
  const workDir = fs.mkdtempSync(path.join(os.tmpdir(), "dacx-libmpv-"));
  try {
    const source = await fetchReport(context, pin, workDir);
    if (source.report.commit !== manifest.commit || source.report.targets[target].sha256 !== entry.archive_sha256) {
      throw new Error(`${MANIFEST_LABEL} is stale: the pinned report lists a different commit or archive for ${target}. Run 'npm run get:libmpv:update'.`);
    }
    const stage = await stageTarget(context, source, target, workDir);
    for (const [name, digest] of Object.entries(entry.files)) {
      if (stage.files[name] !== digest) {
        fs.rmSync(stage.staging, { recursive: true, force: true });
        throw new Error(`SHA-256 mismatch for ${target} ${name} (checksums.json expects ${digest}, archive has ${stage.files[name]}). Nothing was installed.`);
      }
    }
    commitStages([stage]);
  } finally {
    fs.rmSync(workDir, { recursive: true, force: true });
  }
}

function resolveContext(options = {}) {
  const context = {
    rootDir: repoRoot(options),
    offline: Boolean(options.offline),
    force: Boolean(options.force),
    fetchImpl: options.fetchImpl || globalThis.fetch,
    archiveTools: options.archiveTools,
  };
  if (typeof context.fetchImpl !== "function") throw new Error("A Fetch API implementation is required.");
  return context;
}

async function ensureTarget(context, pin, manifest, target) {
  if (!hasOwn(TARGETS, target)) throw new Error(`Unsupported libmpv target '${target}'.`);
  const entry = manifestEntry(manifest, target);
  const paths = treePaths(context.rootDir, target);
  let installed = false;
  let problem = null;
  try {
    installed = await verifyInstalled(paths, pin, manifest, target);
  } catch (error) {
    problem = error;
  }
  let status = "current";
  if (!installed || context.force) {
    if (context.offline) {
      throw problem ?? new Error(`libmpv ${target} is not installed under ${installRelativePath(target)}. Run 'npm run get:libmpv' with network access.`);
    }
    await installTarget(context, pin, manifest, target);
    if (!await verifyInstalled(paths, pin, manifest, target)) {
      throw new Error(`${INTEGRITY_PREFIX} ${installRelativePath(target)}: install did not complete.`);
    }
    status = "installed";
  }
  return {
    ...targetFilesApi(target, paths.filesDir),
    status,
    version: pin.version,
    commit: manifest.commit,
    archiveSha256: entry.archive_sha256,
    reportSha256: pin.reportSha256,
    sourceReportPath: paths.sourceReportPath,
    receiptPath: paths.receiptPath,
  };
}

/**
 * Return verified paths for one target under resources/libmpv/<os>/<arch>/.
 * A current install is reused without network access or 7-Zip; a missing or
 * modified one is replaced from the pinned release unless `offline` is set.
 */
export async function resolveLibmpvFiles(target, options = {}) {
  if (!hasOwn(TARGETS, target)) throw new Error(`Unsupported libmpv target '${target}'.`);
  const context = resolveContext(options);
  const pin = readPin(context.rootDir);
  return ensureTarget(context, pin, loadChecksums(context.rootDir, pin), target);
}

function writeFileAtomic(filePath, text) {
  const temporary = `${filePath}.tmp-${process.pid}-${crypto.randomBytes(5).toString("hex")}`;
  fs.writeFileSync(temporary, text, { flag: "wx" });
  try {
    fs.renameSync(temporary, filePath);
  } catch (error) {
    fs.rmSync(temporary, { force: true });
    throw error;
  }
}

function pinFor(version, reportSha256) {
  const releaseTag = `libmpv-${version}`;
  return {
    version,
    releaseTag,
    reportUrl: `https://github.com/BurntToasters/ffmpeg_osx-builder/releases/download/${releaseTag}/libmpv-report.json`,
    reportSha256,
  };
}

/**
 * Download all six targets of a release, regenerate checksums.json (and .libmpv
 * for a new version), and install them. Everything is staged first, so a failure
 * leaves the pin, the manifest, and every installed target as they were.
 */
export async function updateLibmpv(options = {}) {
  const context = resolveContext(options);
  const output = (line) => writeOutput(options.stdout, line);
  let currentPin = null;
  try {
    currentPin = readPin(context.rootDir);
  } catch (error) {
    if (!options.version) throw error;
  }
  const version = options.version || currentPin.version;
  if (!/^\d+\.\d+\.\d+$/.test(version)) throw new Error("--version must be a stable x.y.z value.");
  const pinned = Boolean(currentPin && currentPin.version === version);
  let previousManifest = null;
  try {
    previousManifest = loadChecksums(context.rootDir, null);
  } catch {
    // A damaged manifest is exactly what this flow replaces.
  }
  const pinPath = path.join(context.rootDir, ".libmpv");
  const manifestPath = checksumsPath(context.rootDir);
  const previousPinText = fs.existsSync(pinPath) ? fs.readFileSync(pinPath, "utf8") : null;
  const previousManifestText = fs.existsSync(manifestPath) ? fs.readFileSync(manifestPath, "utf8") : null;
  const workDir = fs.mkdtempSync(path.join(os.tmpdir(), "dacx-libmpv-update-"));
  const stages = [];
  try {
    const source = await fetchReport(context, pinned ? currentPin : pinFor(version, null), workDir, { pinned });
    output(`libmpv ${version} report ${source.pin.reportSha256} (builder commit ${source.report.commit})${pinned ? ", matches .libmpv" : ", NEW PIN: cross-check this digest against the release"}`);
    for (const target of EXPECTED_TARGETS) {
      output(`[${target}] downloading and verifying ${TARGETS[target].archive} ...`);
      stages.push(await stageTarget(context, source, target, workDir));
    }
    const manifest = buildChecksumsManifest({
      pin: source.pin,
      commit: source.report.commit,
      targets: Object.fromEntries(stages.map((stage) => [stage.target, stage])),
    });
    const changes = [];
    for (const target of EXPECTED_TARGETS) {
      const before = previousManifest?.targets?.[target]?.files || {};
      const after = manifest.targets[target].files;
      for (const name of new Set([...Object.keys(before), ...Object.keys(after)])) {
        if (before[name] !== after[name]) changes.push({ target, file: name, before: before[name] ?? null, after: after[name] ?? null });
      }
    }
    fs.mkdirSync(path.dirname(manifestPath), { recursive: true });
    commitStages(stages, () => {
      try {
        writeFileAtomic(manifestPath, `${JSON.stringify(manifest, null, 2)}\n`);
        writeFileAtomic(pinPath, `${JSON.stringify({
          version: source.pin.version,
          release_tag: source.pin.releaseTag,
          report_url: source.pin.reportUrl,
          report_sha256: source.pin.reportSha256,
        }, null, 2)}\n`);
      } catch (error) {
        if (previousManifestText === null) fs.rmSync(manifestPath, { force: true });
        else fs.writeFileSync(manifestPath, previousManifestText);
        if (previousPinText !== null) fs.writeFileSync(pinPath, previousPinText);
        throw error;
      }
    });
    for (const change of changes) {
      output(`  ${change.target} ${change.file}: ${change.before ?? "(none)"} -> ${change.after ?? "(removed)"}`);
    }
    output(`${changes.length} file checksum(s) changed. Review, then commit .libmpv and ${MANIFEST_LABEL}.`);
    return { status: "ok", version, commit: source.report.commit, reportSha256: source.pin.reportSha256, manifest, changes };
  } finally {
    for (const stage of stages) fs.rmSync(stage.staging, { recursive: true, force: true });
    fs.rmSync(workDir, { recursive: true, force: true });
  }
}

export function parseArgs(argv = [], platform = process.platform) {
  const options = { targets: [], offline: false, force: false, update: false, version: null, help: false };
  let all = false;
  for (let index = 0; index < argv.length; index += 1) {
    const arg = argv[index];
    if (arg === "--help" || arg === "-h") {
      options.help = true;
      continue;
    }
    if (arg === "--offline" || arg === "--check") {
      options.offline = true;
      continue;
    }
    if (arg === "--missing-only") continue;
    if (arg === "--force") {
      options.force = true;
      continue;
    }
    if (arg === "--all") {
      all = true;
      continue;
    }
    if (arg === "--update") {
      options.update = true;
      continue;
    }
    if (arg === "--version") {
      const version = argv[index + 1];
      if (!version || !/^\d+\.\d+\.\d+$/.test(version)) throw new Error("--version requires a stable x.y.z value.");
      index += 1;
      options.version = version;
      continue;
    }
    if (arg === "--target") {
      const target = argv[index + 1];
      if (!target || target.startsWith("--")) throw new Error("--target requires a target in os-arch form.");
      index += 1;
      if (!hasOwn(TARGETS, target)) {
        throw new Error(`Unsupported target '${target}'. Choose one of: ${EXPECTED_TARGETS.join(", ")}.`);
      }
      if (!options.targets.includes(target)) options.targets.push(target);
      continue;
    }
    throw new Error(`Unknown argument: ${arg}`);
  }
  if (options.version && !options.update) throw new Error("--version is only valid with --update.");
  if (options.force && options.offline) throw new Error("--force cannot be combined with --check/--offline.");
  if (all) options.targets = [...EXPECTED_TARGETS];
  else if (options.targets.length === 0) options.targets = defaultTargetsForPlatform(platform);
  return options;
}

function helpText() {
  return `Usage: npm run get:libmpv [-- --target os-arch | --all] [--force] [--check]

Installs the libmpv release pinned by .libmpv into resources/libmpv/<os>/<arch>/
and verifies every file against the tracked resources/libmpv/checksums.json.

Targets:
  Default: ${DEFAULT_TARGETS.join(", ")}
  --target: repeat with one of ${EXPECTED_TARGETS.join(", ")}
  --all: all six targets (npm run get:libmpv:all)

Modes:
  (default)        Leave verified targets alone; fetch only missing or modified
                   ones (npm run libmpv:ensure). --missing-only is accepted.
  --force          Download and reinstall even when the target verifies.
  --check          Verify only. No network, no 7-Zip (npm run libmpv:check).
                   --offline is the same mode.
  --update         Download all six targets, regenerate checksums.json, and
                   install them (npm run get:libmpv:update). Add --version x.y.z
                   to move .libmpv to a new libmpv-x.y.z release.

7-Zip (7zz, 7z, or 7za) is needed only when an archive is extracted; the
default Windows and Homebrew install locations are found without PATH changes.
npm run setup:<mac|win|linux> installs it.

Platform worker API:
  import { resolveLibmpvFiles } from "./scripts/get-libmpv.js";
  const result = await resolveLibmpvFiles("linux-x64");
  result.libraryPath, result.includeDir, result.headers, result.notices,
  result.sourceReportPath, and result.receiptPath are verified install paths.
`;
}

function writeOutput(output, value) {
  if (typeof output === "function") output(value);
  else if (output?.write) output.write(`${value}\n`);
  else console.log(value);
}

export async function main(argv = process.argv.slice(2), runtime = {}) {
  const parsed = parseArgs(argv);
  if (parsed.help) {
    writeOutput(runtime.stdout, helpText());
    return { status: "help" };
  }
  if (parsed.update) {
    return updateLibmpv({ ...runtime, version: parsed.version });
  }
  const context = resolveContext({ ...runtime, offline: parsed.offline, force: parsed.force });
  const pin = readPin(context.rootDir);
  const manifest = loadChecksums(context.rootDir, pin);
  const verified = [];
  for (const target of parsed.targets) {
    const result = await ensureTarget(context, pin, manifest, target);
    verified.push(result);
    writeOutput(runtime.stdout, `${result.status === "installed" ? "Installed" : "Verified"} libmpv ${result.version} ${target}: ${result.directory}`);
  }
  return { status: "ok", version: pin.version, commit: manifest.commit, targets: verified };
}

if (isDirectExecution(import.meta.url)) {
  main().catch((error) => {
    console.error(`❌ get:libmpv failed: ${error.message}`);
    process.exitCode = 1;
  });
}
