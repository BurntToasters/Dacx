#!/usr/bin/env node

import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { resolveLibmpvFiles } from "./get-libmpv.js";
import {
  LIBMPV_HEADER_NAMES,
  LIBMPV_LEGAL_NAMES,
  stageResolvedLinuxLibmpv,
  verifyResolvedLinuxLibmpv,
} from "./bundle-linux-native-libs.js";

const ROOT = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const STAGE_SCHEMA = "dacx.linux-libmpv-stage.v2";
const LEGACY_STAGE_SCHEMA = "dacx.linux-libmpv-stage.v1";
const LEGACY_PRODUCT_VERSION = "0.42.0";
// mpv's Meson pkg.generate() uses client_api_version from this verified header.
// resolved.version is the separate FFmpeg-builder archive release (9.0.2).
const PROVENANCE = "share/doc/dacx/libmpv";
const HEADER_PATHS = LIBMPV_HEADER_NAMES.flatMap((name) => [
  `include/mpv/${name}.h`,
  `${PROVENANCE}/include/mpv/${name}.h`,
]);
const PAYLOAD_PATHS = [
  "lib/libmpv.so.2",
  "lib/pkgconfig/mpv.pc",
  ...HEADER_PATHS,
  ...LIBMPV_LEGAL_NAMES.map((name) => `${PROVENANCE}/${name}`),
  `${PROVENANCE}/source-report.json`,
  `${PROVENANCE}/source-receipt.json`,
];
const EXPECTED_DIRECTORIES = [
  "include",
  "include/mpv",
  "lib",
  "lib/pkgconfig",
  "share",
  "share/doc",
  "share/doc/dacx",
  PROVENANCE,
  `${PROVENANCE}/include`,
  `${PROVENANCE}/include/mpv`,
].sort();

function sha256(value) {
  return crypto.createHash("sha256").update(value).digest("hex");
}

function fileSha256(filePath) {
  return sha256(fs.readFileSync(filePath));
}

function pkgConfigPath(value) {
  return value.replace(/\\/gu, "\\\\").replace(/ /gu, "\\ ");
}

function pkgConfigContents(destinationRoot, version) {
  return [
    `prefix=${pkgConfigPath(destinationRoot)}`,
    "libdir=${prefix}/lib",
    "includedir=${prefix}/include",
    "",
    "Name: mpv",
    "Description: Dacx verified libmpv runtime",
    `Version: ${version}`,
    "Libs: -L${libdir} -lmpv",
    "Cflags: -I${includedir}",
    "",
  ].join("\n");
}

function clientApiVersionFromHeader(header) {
  const matches = [...String(header).matchAll(
    /^\s*#\s*define\s+MPV_CLIENT_API_VERSION\s+MPV_MAKE_VERSION\s*\(\s*(\d+)\s*,\s*(\d+)\s*\)\s*$/gmu,
  )];
  if (matches.length !== 1) {
    throw new Error(
      "Verified mpv client.h must define exactly one valid client API version as MPV_CLIENT_API_VERSION MPV_MAKE_VERSION(major, minor).",
    );
  }
  const major = Number(matches[0][1]);
  const minor = Number(matches[0][2]);
  if (!Number.isSafeInteger(major) || !Number.isSafeInteger(minor)) {
    throw new Error("Verified mpv client API version is outside the supported integer range.");
  }
  return `${major}.${minor}.0`;
}

function resolvedClientApiVersion(verified) {
  const clientPath = verified.requiredPaths.get("include/mpv/client.h");
  if (!clientPath) {
    throw new Error("Verified libmpv source omitted include/mpv/client.h for API version discovery.");
  }
  return clientApiVersionFromHeader(fs.readFileSync(clientPath, "utf8"));
}

function expectedStageFiles(destinationRoot, resolved, verified, mpvApiVersion) {
  const sources = {
    "lib/libmpv.so.2": resolved.libraryPath,
    ...Object.fromEntries(LIBMPV_HEADER_NAMES.flatMap((name) => [
      [`include/mpv/${name}.h`, resolved.headers[name]],
      [`${PROVENANCE}/include/mpv/${name}.h`, resolved.headers[name]],
    ])),
    ...Object.fromEntries(LIBMPV_LEGAL_NAMES.map((name) => [
      `${PROVENANCE}/${name}`,
      resolved.notices[name],
    ])),
  };
  const files = new Map();
  for (const [relative, sourcePath] of Object.entries(sources)) {
    files.set(relative, fs.readFileSync(sourcePath));
  }
  files.set("lib/pkgconfig/mpv.pc", Buffer.from(
    pkgConfigContents(destinationRoot, mpvApiVersion),
  ));
  files.set(`${PROVENANCE}/source-report.json`, verified.reportBytes);
  files.set(`${PROVENANCE}/source-receipt.json`, verified.receiptBytes);
  return files;
}

function markerBytes(files, verified, mpvApiVersion) {
  const marker = {
    schema: STAGE_SCHEMA,
    owner: "Dacx Linux libmpv staging",
    target: "linux-x64",
    providerReleaseVersion: verified.receipt.version,
    mpvApiVersion,
    reportSha256: verified.receipt.report_sha256,
    archiveSha256: verified.receipt.archive_sha256,
    files: Object.fromEntries([...files]
      .sort(([left], [right]) => left.localeCompare(right))
      .map(([relative, bytes]) => [relative, sha256(bytes)])),
  };
  return Buffer.from(`${JSON.stringify(marker, null, 2)}\n`);
}

function walkStage(root) {
  const files = new Map();
  const directories = [];
  const symlinks = new Map();
  const rootStat = fs.lstatSync(root, { throwIfNoEntry: false });
  if (!rootStat?.isDirectory() || rootStat.isSymbolicLink()) return null;

  function visit(directory, relative = "") {
    for (const entry of fs.readdirSync(directory, { withFileTypes: true })) {
      const name = relative ? `${relative}/${entry.name}` : entry.name;
      const absolute = path.join(directory, entry.name);
      const stat = fs.lstatSync(absolute);
      if (stat.isSymbolicLink()) {
        symlinks.set(name, fs.readlinkSync(absolute));
      } else if (stat.isDirectory()) {
        directories.push(name);
        visit(absolute, name);
      } else if (stat.isFile() && stat.size > 0) {
        files.set(name, fs.readFileSync(absolute));
      } else {
        throw new Error(`Linux libmpv stage contains a special or empty file: ${name}`);
      }
    }
  }
  visit(root);
  directories.sort();
  return { files, directories, symlinks };
}

function stageReceiptIsInternallyValid(tree, root, pkgConfigPrefix, allowedPkgConfigVersions) {
  try {
    const receiptBytes = tree.files.get(`${PROVENANCE}/source-receipt.json`);
    const reportBytes = tree.files.get(`${PROVENANCE}/source-report.json`);
    if (!receiptBytes || !reportBytes) return null;
    const receipt = JSON.parse(receiptBytes.toString("utf8"));
    const report = JSON.parse(reportBytes.toString("utf8"));
    if (receipt.schema !== "dacx.libmpv.source-receipt.v1" ||
        receipt.target !== "linux-x64" ||
        !/^\d+\.\d+\.\d+$/u.test(receipt.version || "") ||
        report.success !== true || report.version !== receipt.version ||
        report.commit !== receipt.commit ||
        sha256(reportBytes) !== receipt.report_sha256 ||
        report.targets?.["linux-x64"]?.sha256 !== receipt.archive_sha256) return null;
    for (const name of ["libmpv.so.2", ...LIBMPV_HEADER_NAMES.map((entry) => `include/mpv/${entry}.h`), ...LIBMPV_LEGAL_NAMES]) {
      if (!/^[a-f0-9]{64}$/u.test(receipt.files?.[name] || "")) return null;
      const stagedRelative = name === "libmpv.so.2"
        ? "lib/libmpv.so.2"
        : name.startsWith("include/")
          ? name
          : `${PROVENANCE}/${name}`;
      const bytes = tree.files.get(stagedRelative);
      if (!bytes || sha256(bytes) !== receipt.files[name]) return null;
      if (name.startsWith("include/")) {
        const provenanceBytes = tree.files.get(`${PROVENANCE}/${name}`);
        if (!provenanceBytes || sha256(provenanceBytes) !== receipt.files[name]) return null;
      }
    }
    const pkgConfig = tree.files.get("lib/pkgconfig/mpv.pc")?.toString("utf8");
    const versions = allowedPkgConfigVersions ?? [
      receipt.version,
      clientApiVersionFromHeader(tree.files.get("include/mpv/client.h").toString("utf8")),
    ];
    if (!versions.some(
      (version) => pkgConfig === pkgConfigContents(pkgConfigPrefix, version),
    )) return null;
    return receipt;
  } catch {
    return null;
  }
}

function isRecognizedOwnedStage(root, pkgConfigPrefix = root) {
  const tree = walkStage(root);
  if (!tree) return false;
  if (tree.directories.join("\n") !== EXPECTED_DIRECTORIES.join("\n")) return false;
  if (tree.symlinks.size !== 1 || tree.symlinks.get("lib/libmpv.so") !== "libmpv.so.2") return false;
  const markerBytesValue = tree.files.get(".dacx-linux-libmpv-stage.json");
  const fileNames = [...tree.files.keys()].filter((name) => name !== ".dacx-linux-libmpv-stage.json").sort();
  if (fileNames.join("\n") !== [...PAYLOAD_PATHS].sort().join("\n")) return false;
  let mpvApiVersion;
  let marker;
  try {
    mpvApiVersion = clientApiVersionFromHeader(
      tree.files.get("include/mpv/client.h").toString("utf8"),
    );
    if (markerBytesValue) marker = JSON.parse(markerBytesValue.toString("utf8"));
  } catch {
    return false;
  }
  const allowedPkgConfigVersions = markerBytesValue
    ? marker?.schema === LEGACY_STAGE_SCHEMA && marker.mpvApiVersion === LEGACY_PRODUCT_VERSION
      ? [LEGACY_PRODUCT_VERSION]
      : marker?.schema === STAGE_SCHEMA && marker.mpvApiVersion === mpvApiVersion
        ? [mpvApiVersion]
        : []
    : [];
  const receipt = stageReceiptIsInternallyValid(
    tree,
    root,
    pkgConfigPrefix,
    markerBytesValue ? allowedPkgConfigVersions : undefined,
  );
  if (!receipt) return false;
  if (!markerBytesValue) return true;
  try {
    const legacyMarker = marker.schema === LEGACY_STAGE_SCHEMA &&
      marker.mpvApiVersion === LEGACY_PRODUCT_VERSION;
    const currentMarker = marker.schema === STAGE_SCHEMA &&
      marker.mpvApiVersion === mpvApiVersion;
    if ((!legacyMarker && !currentMarker) || marker.owner !== "Dacx Linux libmpv staging" ||
        marker.target !== "linux-x64" || marker.providerReleaseVersion !== receipt.version ||
        marker.reportSha256 !== receipt.report_sha256 || marker.archiveSha256 !== receipt.archive_sha256) return false;
    const actualHashes = Object.fromEntries([...tree.files]
      .filter(([name]) => name !== ".dacx-linux-libmpv-stage.json")
      .sort(([left], [right]) => left.localeCompare(right))
      .map(([name, bytes]) => [name, sha256(bytes)]));
    if (JSON.stringify(marker.files) !== JSON.stringify(actualHashes)) return false;
    return (
      tree.files.get("lib/pkgconfig/mpv.pc").toString("utf8") ===
        pkgConfigContents(pkgConfigPrefix, currentMarker ? mpvApiVersion : LEGACY_PRODUCT_VERSION));
  } catch {
    return false;
  }
}

function treeFingerprint(root) {
  const tree = walkStage(root);
  if (!tree) return null;
  const entries = [
    ...tree.directories.map((name) => `${name}\0directory`),
    ...[...tree.files].map(([name, bytes]) => `${name}\0file\0${sha256(bytes)}`),
    ...[...tree.symlinks].map(([name, target]) => `${name}\0symlink\0${target}`),
  ].sort();
  return sha256(entries.join("\n"));
}

function assertDestinationDoesNotOverlapSource(destination, resolved) {
  const sourcePaths = [
    resolved.libraryPath,
    resolved.archivePath,
    resolved.sourceReportPath,
    resolved.receiptPath,
    ...Object.values(resolved.headers || {}),
    ...Object.values(resolved.notices || {}),
  ].filter((value) => typeof value === "string");
  const contains = (parent, candidate) => {
    const relative = path.relative(parent, candidate);
    return relative === "" || (!relative.startsWith(`..${path.sep}`) && relative !== ".." && !path.isAbsolute(relative));
  };
  if (sourcePaths.some((source) => contains(destination, path.resolve(source)) || contains(path.resolve(source), destination))) {
    throw new Error("Linux libmpv staging destination overlaps a verified resolver source file.");
  }
}

function safePublish(staging, destination) {
  const existing = fs.lstatSync(destination, { throwIfNoEntry: false });
  if (existing && (!existing.isDirectory() || existing.isSymbolicLink())) {
    throw new Error(`Refusing to replace a non-directory Linux libmpv destination: ${destination}`);
  }
  if (existing && !isRecognizedOwnedStage(destination)) {
    throw new Error(`Refusing to replace an unrecognized existing Linux libmpv destination: ${destination}`);
  }
  const stageFingerprint = treeFingerprint(staging);
  if (existing && treeFingerprint(destination) === stageFingerprint) {
    fs.rmSync(staging, { recursive: true, force: true });
    return { directory: destination, libraryPath: path.join(destination, "lib", "libmpv.so.2"), reused: true };
  }

  const backup = `${destination}.previous-${process.pid}-${crypto.randomBytes(6).toString("hex")}`;
  const movedPrevious = Boolean(existing);
  if (movedPrevious) fs.renameSync(destination, backup);
  let published = false;
  try {
    fs.renameSync(staging, destination);
    published = true;
    if (!isRecognizedOwnedStage(destination) || treeFingerprint(destination) !== stageFingerprint) {
      throw new Error("Published Linux libmpv stage failed its ownership and content check.");
    }
  } catch (error) {
    if (published) fs.rmSync(destination, { recursive: true, force: true });
    if (movedPrevious && fs.existsSync(backup)) fs.renameSync(backup, destination);
    throw error;
  }
  if (movedPrevious) {
    try {
      fs.rmSync(backup, { recursive: true, force: true });
    } catch (error) {
      process.stderr.write(`Warning: validated Linux libmpv stage is active, but previous-stage cleanup failed: ${error.message}\n`);
    }
  }
  return { directory: destination, libraryPath: path.join(destination, "lib", "libmpv.so.2"), reused: false };
}

/** Safely create or refresh only a recognized Dacx-owned stage directory. */
export function stageLinuxLibmpv(destinationValue, resolved) {
  const verified = verifyResolvedLinuxLibmpv(resolved);
  const mpvApiVersion = resolvedClientApiVersion(verified);
  const destination = path.resolve(destinationValue);
  const volumeRoot = path.parse(destination).root;
  if (!destinationValue || destination === volumeRoot || path.basename(destination) === "") {
    throw new Error("Linux libmpv destination must be a non-root directory path.");
  }
  assertDestinationDoesNotOverlapSource(destination, resolved);
  const parent = path.dirname(destination);
  fs.mkdirSync(parent, { recursive: true });
  const realParent = fs.realpathSync(parent);
  const canonicalDestination = path.join(realParent, path.basename(destination));
  if (canonicalDestination === path.parse(canonicalDestination).root) {
    throw new Error("Linux libmpv destination must not be a filesystem root.");
  }
  const existing = fs.lstatSync(canonicalDestination, { throwIfNoEntry: false });
  if (existing?.isSymbolicLink()) {
    throw new Error(`Refusing to replace symlink Linux libmpv destination: ${canonicalDestination}`);
  }

  const staging = fs.mkdtempSync(path.join(realParent, `.${path.basename(canonicalDestination)}.stage-`));
  try {
    stageResolvedLinuxLibmpv(staging, resolved);
    const libDirectory = path.join(staging, "lib");
    fs.mkdirSync(path.join(libDirectory, "pkgconfig"), { recursive: true });
    fs.symlinkSync("libmpv.so.2", path.join(libDirectory, "libmpv.so"));
    fs.writeFileSync(
      path.join(libDirectory, "pkgconfig", "mpv.pc"),
      pkgConfigContents(canonicalDestination, mpvApiVersion),
      { flag: "wx" },
    );
    const files = expectedStageFiles(canonicalDestination, resolved, verified, mpvApiVersion);
    const marker = markerBytes(files, verified, mpvApiVersion);
    fs.writeFileSync(path.join(staging, ".dacx-linux-libmpv-stage.json"), marker, { flag: "wx" });
    if (!isRecognizedOwnedStage(staging, canonicalDestination)) {
      throw new Error("New Linux libmpv stage failed its ownership and content check.");
    }
    const published = safePublish(staging, canonicalDestination);
    return { ...published, target: resolved.target, version: resolved.version };
  } finally {
    fs.rmSync(staging, { recursive: true, force: true });
  }
}

function parseArgs(argv) {
  const options = { destination: null };
  for (let index = 0; index < argv.length; index += 1) {
    if (argv[index] === "--destination") {
      const value = argv[index + 1];
      if (!value || value.startsWith("--")) {
        throw new Error("--destination requires a directory path.");
      }
      options.destination = value;
      index += 1;
      continue;
    }
    if (argv[index] === "--help" || argv[index] === "-h") {
      console.log("Usage: node scripts/stage-linux-libmpv.js --destination <directory>");
      return null;
    }
    throw new Error(`Unknown argument: ${argv[index]}`);
  }
  if (!options.destination) throw new Error("--destination is required.");
  return options;
}

async function main(argv = process.argv.slice(2)) {
  const options = parseArgs(argv);
  if (!options) return;
  const resolved = await resolveLibmpvFiles("linux-x64", { rootDir: ROOT });
  const staged = stageLinuxLibmpv(options.destination, resolved);
  console.log(`Staged verified libmpv ${resolved.version} linux-x64 at ${staged.libraryPath}`);
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main().catch((error) => {
    console.error(`Linux libmpv staging failed: ${error.message}`);
    process.exitCode = 1;
  });
}
