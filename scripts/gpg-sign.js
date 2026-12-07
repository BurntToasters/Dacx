#!/usr/bin/env node

import fs from "fs";
import path from "path";
import crypto from "crypto";
import { execSync, spawnSync } from "child_process";
import { fileURLToPath } from "url";
import githubCli from "./github-cli.cjs";
import verifyDraftRelease from "./verify-draft-release.cjs";
import { isDirectExecution } from "./direct-execution.js";

const { assertGitHubCliAuthenticated, githubApi, uploadReleaseAsset } = githubCli;
// Per-platform asset names that verify-draft-release.cjs checks.
const { PLATFORM_PROOF_ASSETS } = verifyDraftRelease;
const PLATFORM_BY_PROCESS = { win32: "windows", darwin: "macos", linux: "linux" };

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(__dirname, "..");
const releaseDir = path.join(root, "release");
const pkg = JSON.parse(fs.readFileSync(path.join(root, "package.json"), "utf-8"));

const VERSION = pkg.version;
const TAG = `v${VERSION}`;

const GPG_KEY_ID = process.env.GPG_KEY_ID;
const GPG_PASSPHRASE = process.env.GPG_PASSPHRASE;
const REPO_OWNER = process.env.GH_REPO_OWNER || "BurntToasters";
const REPO_NAME = process.env.GH_REPO_NAME || "Dacx";
const TAG_DOWNLOAD_BASE_URL = `https://github.com/${REPO_OWNER}/${REPO_NAME}/releases/download/${encodeURIComponent(TAG)}`;
const RELEASE_DOWNLOAD_BASE_URL = (
  process.env.RELEASE_DOWNLOAD_BASE_URL || TAG_DOWNLOAD_BASE_URL
).replace(/\/+$/, "");
const RELEASE_NOTES = process.env.RELEASE_NOTES || "";
const RELEASE_PUB_DATE = process.env.RELEASE_PUB_DATE || new Date().toISOString();
const ALLOW_ASSET_REPLACE = !/^(0|false|no|off)$/i.test(
  String(process.env.ALLOW_ASSET_REPLACE || "false").trim(),
);

// ── Artifact detection ───────────────────────────────────────

const ext = (e) => (n) => n.toLowerCase().endsWith(e);
const rx = (r) => (n) => r.test(n);
const isChecksumTextName = rx(/^SHA256SUMS(?:-[a-z0-9_]+(?:-[a-z0-9_]+)?)?\.txt$/i);
const isUpdateManifestName = rx(/^Dacx-update-manifest-[A-Za-z0-9_-]+\.json$/);
const isUpdateManifestSigName = rx(/^Dacx-update-manifest-[A-Za-z0-9_-]+\.json\.sig$/);
const isRetiredLinuxPackageArtifact = rx(/\.(?:deb|rpm)(?:\.(?:asc|sig|sha256))?$/i);

const ARTIFACT_RULES = [
  ext(".msi"),
  ext(".dmg"),
  ext(".zip"),
  ext(".flatpak"),
  rx(/\.appimage$/i),
  rx(/\.tar\.gz$/i),
  rx(/\.(?:msi|dmg|flatpak|appimage|zip)\.sig$/i),
  rx(/\.tar\.gz\.sig$/i),
];

const SIGN_RULES = [
  ext(".msi"),
  ext(".dmg"),
  ext(".flatpak"),
  rx(/\.appimage$/i),
  rx(/\.zip$/i),
  rx(/\.tar\.gz$/i),
];

const isArtifact = (name) => ARTIFACT_RULES.some((r) => r(name));
const isSignable = (name) => SIGN_RULES.some((r) => r(name));

// Flutter build output locations
const SEARCH_DIRS = [
  path.join(root, "build"),
  path.join(root, "release"),
];

// ── Artifact naming ──────────────────────────────────────────

function cleanArtifactBaseName(name) {
  // macOS
  if (/\.app\.tar\.gz$/i.test(name)) return "Dacx-macOS.app.tar.gz";
  if (/\.dmg$/i.test(name)) return "Dacx-macOS.dmg";
  if (/^dacx.*\.zip$/i.test(name) && /mac/i.test(name)) return "Dacx-macOS.zip";

  // Windows
  if (/\.msi$/i.test(name)) return "Dacx-Windows-x64.msi";

  // Linux
  if (/amd64\.deb$/i.test(name) || /x86_64\.deb$/i.test(name)) return "Dacx-Linux-amd64.deb";
  if (/aarch64\.deb$/i.test(name) || /arm64\.deb$/i.test(name)) return "Dacx-Linux-arm64.deb";

  if (/x86_64\.rpm$/i.test(name) || /amd64\.rpm$/i.test(name)) return "Dacx-Linux-x86_64.rpm";
  if (/aarch64\.rpm$/i.test(name) || /arm64\.rpm$/i.test(name)) return "Dacx-Linux-aarch64.rpm";

  if (/x86_64\.appimage$/i.test(name) || /amd64\.appimage$/i.test(name))
    return "Dacx-Linux-x86_64.AppImage";
  if (/aarch64\.appimage$/i.test(name) || /arm64\.appimage$/i.test(name))
    return "Dacx-Linux-arm64.AppImage";

  if (/x86_64\.flatpak$/i.test(name) || /amd64\.flatpak$/i.test(name))
    return "Dacx-Linux-x86_64.flatpak";
  if (/aarch64\.flatpak$/i.test(name) || /arm64\.flatpak$/i.test(name))
    return "Dacx-Linux-aarch64.flatpak";

  // Generic zip (Linux bundle)
  if (/linux.*\.zip$/i.test(name)) return "Dacx-Linux-x64.zip";

  // Linux tarball
  if (/linux.*\.tar\.gz$/i.test(name) || /x86_64.*\.tar\.gz$/i.test(name))
    return "Dacx-Linux-x86_64.tar.gz";
  if (/aarch64.*\.tar\.gz$/i.test(name) || /arm64.*\.tar\.gz$/i.test(name))
    return "Dacx-Linux-arm64.tar.gz";

  // Windows zip
  if (/windows.*\.zip$/i.test(name)) return "Dacx-Windows-x64.zip";

  return name;
}

function cleanArtifactName(name) {
  if (name.endsWith(".sig")) {
    return `${cleanArtifactBaseName(name.slice(0, -4))}.sig`;
  }
  return cleanArtifactBaseName(name);
}

// Files this run stages in release/ for upload: platform assets, their .asc, checksums and manifests.
function isStagedOutput(name, expectedAssets) {
  const base = name.endsWith(".asc") ? name.slice(0, -4) : name;
  return (
    expectedAssets.has(base) ||
    isChecksumTextName(base) ||
    isUpdateManifestName(name) ||
    isUpdateManifestSigName(name)
  );
}

// ── Version matching ─────────────────────────────────────────

function artifactMatchesVersion(name) {
  const versions = name.match(/\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?/g);
  if (!versions || versions.length === 0) return true;
  return versions.some((v) => v === VERSION || v.startsWith(VERSION + "-"));
}

// ── File collection ──────────────────────────────────────────

// DACX_SIGN_PLATFORM picks the platform; unset falls back to the machine running the signer.
function resolveSignPlatform() {
  const override = (process.env.DACX_SIGN_PLATFORM || "").trim();
  const platform = override || PLATFORM_BY_PROCESS[process.platform] || process.platform;
  if (!Object.hasOwn(PLATFORM_PROOF_ASSETS, platform)) {
    throw new Error(
      `Unknown platform "${platform}" for DACX_SIGN_PLATFORM. Use windows, macos or linux.`,
    );
  }
  return platform;
}

function clearReleaseStaging(preserveNames, expectedAssets) {
  if (!fs.existsSync(releaseDir)) return;
  for (const name of fs.readdirSync(releaseDir)) {
    if (preserveNames.has(name)) continue;
    const fullPath = path.join(releaseDir, name);
    let isFile = false;
    try {
      isFile = fs.statSync(fullPath).isFile();
    } catch {
      continue;
    }
    if (!isFile) continue;
    if (isStagedOutput(name, expectedAssets)) fs.rmSync(fullPath, { force: true });
  }
}

function clearRetiredLinuxPackageArtifacts() {
  if (!fs.existsSync(releaseDir)) return;
  for (const name of fs.readdirSync(releaseDir)) {
    if (!isRetiredLinuxPackageArtifact(name)) continue;
    fs.rmSync(path.join(releaseDir, name), { recursive: true, force: true });
  }
}

function walk(dir, results = []) {
  if (!fs.existsSync(dir)) return results;
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      walk(full, results);
    } else if (entry.isFile() && isArtifact(entry.name)) {
      results.push(full);
    }
  }
  return results;
}

function collectArtifacts(expectedAssets) {
  fs.mkdirSync(releaseDir, { recursive: true });
  clearRetiredLinuxPackageArtifacts();

  const discovered = SEARCH_DIRS.flatMap((d) => walk(d));
  const found = discovered.filter((filePath) =>
    artifactMatchesVersion(path.basename(filePath)),
  );
  if (found.length < discovered.length) {
    console.log(`  ~ Skipped ${discovered.length - found.length} artifact(s) not matching ${VERSION}`);
  }

  // Keep only this platform's assets, newest source per name. Everything else is listed and left alone.
  const newestByName = new Map();
  for (const src of found) {
    const originalName = path.basename(src);
    const cleanName = cleanArtifactName(originalName);
    if (!expectedAssets.has(cleanName)) {
      console.log(`  - ${originalName} (ignored: not an expected asset)`);
      continue;
    }
    // Resolve selection BEFORE clearing so stat() can read existing files.
    const mtimeMs = fs.statSync(src).mtimeMs;
    const current = newestByName.get(cleanName);
    if (!current || mtimeMs > current.mtimeMs) newestByName.set(cleanName, { src, mtimeMs });
  }

  const missing = [...expectedAssets].filter((name) => !newestByName.has(name));
  if (missing.length > 0) {
    throw new Error(`Missing expected asset(s) for ${TAG}: ${missing.join(", ")}`);
  }

  const selected = [...newestByName.entries()].sort(([a], [b]) => a.localeCompare(b));

  // Identify sources that live in release/ so clearReleaseStaging preserves them.
  const preserveNames = new Set();
  for (const [, { src }] of selected) {
    if (path.resolve(path.dirname(src)) === path.resolve(releaseDir)) {
      preserveNames.add(path.basename(src));
    }
  }

  clearReleaseStaging(preserveNames, expectedAssets);

  const collected = [];
  for (const [cleanName, { src }] of selected) {
    const originalName = path.basename(src);
    const dest = path.join(releaseDir, cleanName);
    if (path.resolve(src) !== path.resolve(dest)) {
      fs.copyFileSync(src, dest);
      // Remove the old name if it was in release/ and got renamed
      if (preserveNames.has(originalName)) {
        fs.rmSync(src, { force: true });
      }
    }
    if (cleanName !== originalName) {
      console.log(`  + ${originalName} → ${cleanName}`);
    } else {
      console.log(`  + ${originalName}`);
    }
    collected.push(dest);
  }
  return collected;
}

// ── Checksums ────────────────────────────────────────────────

function sha256(filePath) {
  return crypto.createHash("sha256").update(fs.readFileSync(filePath)).digest("hex");
}

function classifyArtifactPlatform(name) {
  const n = name.toLowerCase();
  if (/windows|\.msi$|\.msix$/.test(n)) {
    const arch = /arm64|aarch64/.test(n) ? "arm64" : "x64";
    return `Windows-${arch}`;
  }
  if (/macos|\.dmg$/.test(n) || (/\.zip$/i.test(n) && /mac/i.test(name))) {
    return "macOS";
  }
  if (/linux|\.appimage$|\.flatpak$/.test(n)) {
    if (/arm64|aarch64/.test(n)) return "Linux-arm64";
    if (/amd64|x86_64|x64/.test(n)) return "Linux-x86_64";
    return "Linux-x86_64";
  }
  return null;
}

function generateChecksums(files) {
  const candidates = files.filter((f) => {
    const name = path.basename(f);
    return !isRetiredLinuxPackageArtifact(name) && !name.endsWith(".asc") && !isChecksumTextName(name);
  });

  if (candidates.length === 0) return [];

  // Group by platform
  const groups = new Map();
  for (const f of candidates) {
    const platform = classifyArtifactPlatform(path.basename(f));
    const key = platform || "other";
    if (!groups.has(key)) groups.set(key, []);
    groups.get(key).push(f);
  }

  const outFiles = [];
  for (const [platform, platformFiles] of Array.from(groups.entries()).sort((a, b) => a[0].localeCompare(b[0]))) {
    const entries = platformFiles
      .sort((a, b) => path.basename(a).localeCompare(path.basename(b)))
      .map((f) => `${sha256(f)}  ${path.basename(f)}`);

    const fileName = `SHA256SUMS-${platform}.txt`;
    const out = path.join(releaseDir, fileName);
    fs.writeFileSync(out, entries.join("\n") + "\n");
    console.log(`  + ${fileName} (${entries.length} entries)`);
    outFiles.push(out);
  }
  return outFiles;
}

function updateManifestPrivateKey() {
  const encoded = (
    process.env.DACX_UPDATE_PRIVATE_KEY_PKCS8_BASE64 ||
    process.env.WINDOWS_UPDATE_PRIVATE_KEY_PKCS8_BASE64 ||
    ""
  ).trim();
  if (!encoded) return null;
  return crypto.createPrivateKey({
    key: Buffer.from(encoded, "base64"),
    format: "der",
    type: "pkcs8",
  });
}

function generateWindowsUpdateManifest(files) {
  const msi = files.find((f) => path.basename(f).toLowerCase() === "dacx-windows-x64.msi");
  if (!msi) return [];

  const key = updateManifestPrivateKey();
  if (!key) {
    console.error(
      "DACX_UPDATE_PRIVATE_KEY_PKCS8_BASE64 is required to sign the Windows update manifest.",
    );
    console.error("Generate one with: node scripts/generate-update-key.js");
    process.exit(1);
  }

  const manifest = {
    schema: 1,
    app: "Dacx",
    platform: "Windows-x64",
    version: VERSION,
    released_at: new Date().toISOString(),
    assets: {
      [path.basename(msi)]: sha256(msi),
    },
  };
  const body = `${JSON.stringify(manifest, null, 2)}\n`;
  const manifestPath = path.join(releaseDir, "Dacx-update-manifest-Windows-x64.json");
  const signaturePath = `${manifestPath}.sig`;
  fs.writeFileSync(manifestPath, body, "utf8");
  const signature = crypto.sign(null, Buffer.from(body, "utf8"), key);
  fs.writeFileSync(signaturePath, `${signature.toString("base64")}\n`, "utf8");
  console.log("  + Dacx-update-manifest-Windows-x64.json");
  console.log("  + Dacx-update-manifest-Windows-x64.json.sig");
  return [manifestPath, signaturePath];
}

// ── GPG signing ──────────────────────────────────────────────

function signFile(filePath) {
  const asc = `${filePath}.asc`;
  const args = ["--batch", "--yes", "--armor", "--detach-sign"];
  if (GPG_KEY_ID) {
    args.push("--local-user", GPG_KEY_ID);
  }
  const usePassphraseStdin = Boolean(GPG_PASSPHRASE);
  if (usePassphraseStdin) {
    args.push("--pinentry-mode", "loopback", "--passphrase-fd", "0");
  }
  args.push("--output", asc, filePath);

  const result = spawnSync("gpg", args, {
    stdio: "pipe",
    input: usePassphraseStdin ? `${GPG_PASSPHRASE}\n` : undefined,
  });
  if (result.error) throw result.error;
  if (result.status !== 0) {
    throw new Error(`GPG signing failed: ${result.stderr?.toString() || "unknown error"}`);
  }
  return asc;
}

function signArtifacts(files) {
  const ascFiles = [];
  for (const f of files) {
    if (isSignable(path.basename(f))) {
      ascFiles.push(signFile(f));
      console.log(`  + ${path.basename(f)}.asc`);
    }
  }
  return ascFiles;
}

// ── GitHub API ───────────────────────────────────────────────

function ghRequest(method, endpoint, body) {
  return Promise.resolve(githubApi(method, endpoint, body));
}

const RELEASE_PAGE_SIZE = 100;

// Reads every page of the release listing. Never creates a release.
async function listAllReleases(api) {
  const releases = [];
  for (let page = 1; ; page += 1) {
    const batch = await api(
      "GET",
      `/repos/${REPO_OWNER}/${REPO_NAME}/releases?per_page=${RELEASE_PAGE_SIZE}&page=${page}`,
    );
    if (!Array.isArray(batch)) throw new Error("GitHub returned an unexpected release listing.");
    releases.push(...batch);
    if (batch.length < RELEASE_PAGE_SIZE) return releases;
  }
}

async function findReleaseForTag({ api = githubApi, allowPublished = false } = {}) {
  const matches = (await listAllReleases(api)).filter((r) => r.tag_name === TAG);
  const drafts = matches.filter((r) => r.draft);
  const published = matches.filter((r) => !r.draft);
  if (published.length > 0 && !allowPublished) {
    throw new Error(`Release ${TAG} is published. Pass --allow-published to upload to it.`);
  }
  const release = drafts[0] ?? published[0];
  if (!release) {
    throw new Error(
      `No draft release for ${TAG}. Run node scripts/ensure-draft-release.cjs first.`,
    );
  }
  return release;
}

async function listReleaseAssets(releaseId) {
  const assets = await ghRequest(
    "GET",
    `/repos/${REPO_OWNER}/${REPO_NAME}/releases/${releaseId}/assets?per_page=100`,
  );
  return Array.isArray(assets) ? assets : [];
}

async function uploadAssetWithReplace(release, filePath) {
  const releaseTag = release.tag_name || TAG;
  try {
    uploadReleaseAsset(`${REPO_OWNER}/${REPO_NAME}`, releaseTag, filePath);
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    if (err?.statusCode !== 422 && !/already[_ ]exists/i.test(message)) throw err;
    const fileName = path.basename(filePath);
    const assets = await listReleaseAssets(release.id);
    const existing = assets.find(
      (a) => a?.name === fileName && typeof a.id === "number",
    );
    if (!existing) throw err;

    if (!release.draft && !ALLOW_ASSET_REPLACE) {
      throw new Error(
        `Refusing to replace existing asset "${fileName}" on published release ${TAG}. ` +
          "Set ALLOW_ASSET_REPLACE=true to override.",
      );
    }

    uploadReleaseAsset(`${REPO_OWNER}/${REPO_NAME}`, releaseTag, filePath, { clobber: true });
  }
}

// ── Main ─────────────────────────────────────────────────────

async function main() {
  const platform = resolveSignPlatform();
  const expectedAssets = new Set(PLATFORM_PROOF_ASSETS[platform]);
  console.log(`\nDacx ${VERSION} (${platform}): release pipeline\n`);
  assertGitHubCliAuthenticated();

  console.log("[1/4] Checking GPG...");
  if (!GPG_KEY_ID) {
    console.error("GPG_KEY_ID is required. Set it in your environment or .env file.");
    process.exit(1);
  }
  if (!GPG_PASSPHRASE) {
    console.error("GPG_PASSPHRASE is required. Set it in your environment or .env file.");
    process.exit(1);
  }
  try {
    execSync("gpg --version", { stdio: "pipe" });
  } catch {
    console.error("gpg not found. Install GnuPG and try again.");
    process.exit(1);
  }

  console.log("[2/4] Collecting artifacts...");
  const artifacts = collectArtifacts(expectedAssets);

  console.log("[3/4] Generating checksums & signing...");
  const checksumFiles = generateChecksums(artifacts);
  generateWindowsUpdateManifest(artifacts);
  const ascFiles = signArtifacts(artifacts);
  for (const checksumFile of checksumFiles) {
    ascFiles.push(signFile(checksumFile));
    console.log(`  + ${path.basename(checksumFile)}.asc`);
  }

  console.log("[4/4] Uploading to GitHub...");
  const allowPublished = process.argv.slice(2).includes("--allow-published");
  const release = await findReleaseForTag({ allowPublished });
  console.log(`  Release: ${release.html_url || TAG}`);

  const everything = fs
    .readdirSync(releaseDir)
    .filter((name) => isStagedOutput(name, expectedAssets))
    .map((n) => path.join(releaseDir, n));

  for (const f of everything) {
    await uploadAssetWithReplace(release, f);
    console.log(`  ^ ${path.basename(f)}`);
  }

  console.log(`\nDone; ${TAG} uploaded as ${release.draft ? "draft" : "published"}.\n`);
}

if (isDirectExecution(import.meta.url)) {
  main().catch((err) => {
    console.error(err.message || err);
    process.exit(1);
  });
}

export { collectArtifacts, findReleaseForTag };
