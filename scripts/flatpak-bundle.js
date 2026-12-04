#!/usr/bin/env node

import fs from "fs";
import path from "path";
import { spawnSync } from "child_process";
import { fileURLToPath } from "url";

import { vendorLinuxNativeLibs } from "./bundle-linux-native-libs.js";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const root = path.resolve(__dirname, "..");

function run(command, args) {
  const result = spawnSync(command, args, {
    stdio: "inherit",
    cwd: root,
  });
  if (result.error) {
    throw result.error;
  }
  if (result.status !== 0) {
    throw new Error(`${command} exited with code ${result.status}`);
  }
}

function runCapture(command, args) {
  const result = spawnSync(command, args, {
    stdio: ["ignore", "pipe", "pipe"],
    encoding: "utf8",
    cwd: root,
  });
  if (result.error || result.status !== 0) {
    return "";
  }
  return String(result.stdout || "").trim();
}

function normalizeArch(raw) {
  const value = String(raw || "")
    .toLowerCase()
    .trim();
  if (
    value === "x86_64" ||
    value === "amd64" ||
    value === "x64" ||
    value === "x86-64"
  ) {
    return "x86_64";
  }
  if (value === "aarch64" || value === "arm64") {
    return "aarch64";
  }
  return value || "unknown";
}

function detectArch() {
  const envArch = normalizeArch(process.env.FLATPAK_ARCH || "");
  if (envArch !== "unknown") {
    return envArch;
  }

  const flatpakArch = normalizeArch(runCapture("flatpak", ["--default-arch"]));
  if (flatpakArch !== "unknown") {
    return flatpakArch;
  }

  return normalizeArch(process.arch);
}

function olderThan(targetPath, referencePath) {
  try {
    return fs.statSync(targetPath).mtimeMs < fs.statSync(referencePath).mtimeMs;
  } catch {
    return true;
  }
}

function copyDirSync(src, dest) {
  fs.mkdirSync(dest, { recursive: true });
  for (const entry of fs.readdirSync(src, { withFileTypes: true })) {
    const srcPath = path.join(src, entry.name);
    const destPath = path.join(dest, entry.name);
    if (entry.isDirectory()) {
      copyDirSync(srcPath, destPath);
    } else {
      fs.copyFileSync(srcPath, destPath);
    }
  }
}

async function ensurePortableBundle() {
  const portable = path.join(root, "build", "linux-portable", "bundle");
  if (
    fs.existsSync(path.join(portable, "dacx")) &&
    fs.existsSync(path.join(portable, "lib"))
  ) {
    await vendorLinuxNativeLibs(portable);
    return portable;
  }
  const shared = path.join(root, "build", "linux", "x64", "release", "bundle");
  if (!fs.existsSync(path.join(shared, "dacx"))) {
    throw new Error(
      "No Linux bundle found. Run 'npm run build:linux' and " +
        "'node scripts/package-release.js linux' first.",
    );
  }
  console.log("Staging portable bundle for Flatpak...");
  fs.rmSync(path.join(root, "build", "linux-portable"), {
    recursive: true,
    force: true,
  });
  copyDirSync(shared, portable);
  await vendorLinuxNativeLibs(portable);
  return portable;
}

function resolveManifestPath() {
  const candidates = [
    process.env.FLATPAK_MANIFEST,
    "run.rosie.dacx.yml",
    "run.rosie.dacx.yaml",
    "flatpak/run.rosie.dacx.yml",
    "flatpak/run.rosie.dacx.yaml",
  ].filter(Boolean);

  for (const candidate of candidates) {
    const manifestPath = path.resolve(root, candidate);
    if (fs.existsSync(manifestPath)) {
      return manifestPath;
    }
  }

  throw new Error(
    "Flatpak manifest not found. Set FLATPAK_MANIFEST or add run.rosie.dacx.yml.",
  );
}

async function main() {
  if (process.platform !== "linux") {
    throw new Error("Flatpak bundling is only supported on Linux hosts.");
  }

  const manifestPath = resolveManifestPath();

  await ensurePortableBundle();

  const noticesPath = path.join(root, "build", "THIRD_PARTY_NOTICES.txt");
  if (!fs.existsSync(noticesPath)) {
    console.log("Generating third-party notices for Flatpak...");
    run(process.execPath, [path.join(root, "scripts", "generate-licenses.js")]);
  }
  if (!fs.existsSync(noticesPath)) {
    throw new Error(
      "Missing build/THIRD_PARTY_NOTICES.txt; run npm run licenses before flatpak:bundle",
    );
  }

  // Flatpak export rejects icons larger than 512x512. The source icon is
  // 1024x1024, so resize it for the flatpak build.
  const sourceIcon = path.join(root, "assets", "icon", "icon.png");
  const flatpakIcon = path.join(root, "build", "flatpak-icon-512.png");
  if (!fs.existsSync(flatpakIcon) || olderThan(flatpakIcon, sourceIcon)) {
    console.log("Resizing icon to 512x512 for Flatpak...");
    run("magick", [sourceIcon, "-resize", "512x512", flatpakIcon]);
  }

  const rootManifest = path.join(root, "run.rosie.dacx.yaml");
  const manifestIsAtRoot =
    path.resolve(manifestPath) === path.resolve(rootManifest);
  let tempManifestCreated = false;
  if (!manifestIsAtRoot) {
    fs.copyFileSync(manifestPath, rootManifest);
    tempManifestCreated = true;
  }

  try {
    run("flatpak-builder", [
      "--repo=flatpak-repo",
      "--force-clean",
      "flatpak-build",
      "run.rosie.dacx.yaml",
    ]);
  } finally {
    if (tempManifestCreated) {
      fs.rmSync(rootManifest, { force: true });
    }
  }

  const arch = detectArch();
  const releaseDir = path.join(root, "release");
  fs.mkdirSync(releaseDir, { recursive: true });
  const bundlePath = path.join(releaseDir, `Dacx-Linux-${arch}.flatpak`);

  run("flatpak", [
    "build-bundle",
    "flatpak-repo",
    bundlePath,
    "run.rosie.dacx",
  ]);

  console.log(`Created Flatpak bundle: ${bundlePath}`);
}

main().catch((error) => {
  const message =
    error && typeof error === "object" && "message" in error
      ? String(error.message)
      : String(error);
  console.error(`Flatpak bundle failed: ${message}`);
  process.exitCode = 1;
});
