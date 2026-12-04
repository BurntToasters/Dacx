#!/usr/bin/env node

/**
 * Generate a JSON file listing all Dart/Flutter dependency licenses.
 *
 * Usage: node scripts/generate-licenses.js
 * Output: build/licenses.json
 *
 * Reads the resolved Dart package graph and package locations, resolves each
 * package's LICENSE file from its installed root, and writes a JSON array.
 */

import fs from "fs";
import path from "path";
import os from "os";
import { fileURLToPath, pathToFileURL } from "url";

const root = path.dirname(path.dirname(fileURLToPath(import.meta.url)));

// ── Locate the pub cache ─────────────────────────────────────

function getPubCacheDir() {
  if (process.env.PUB_CACHE) return process.env.PUB_CACHE;
  if (process.platform === "win32") {
    return path.join(os.homedir(), "AppData", "Local", "Pub", "Cache");
  }
  return path.join(os.homedir(), ".pub-cache");
}

// ── Get resolved dependency metadata ─────────────────────────

function getDependencies() {
  const graphPath = path.join(root, ".dart_tool", "package_graph.json");
  let graph;
  try {
    graph = JSON.parse(fs.readFileSync(graphPath, "utf-8"));
  } catch (error) {
    throw new Error(
      `Cannot read resolved package graph at ${graphPath}; run fvm flutter pub get first. ${error.message}`,
    );
  }

  if (!Array.isArray(graph.packages)) {
    throw new Error(`Invalid package graph at ${graphPath}: expected a packages array.`);
  }

  return graph.packages.map((pkg) => {
    if (typeof pkg.name !== "string" || typeof pkg.version !== "string") {
      throw new Error(`Invalid package entry in ${graphPath}: expected name and version strings.`);
    }
    return { name: pkg.name, version: pkg.version };
  });
}

// ── Resolve installed package roots ─────────────────────────

function getPackageRoots() {
  const configPath = path.join(root, ".dart_tool", "package_config.json");
  let config;
  try {
    config = JSON.parse(fs.readFileSync(configPath, "utf-8"));
  } catch (error) {
    throw new Error(
      `Cannot read package locations at ${configPath}; run fvm flutter pub get first. ${error.message}`,
    );
  }

  if (!Array.isArray(config.packages)) {
    throw new Error(`Invalid package config at ${configPath}: expected a packages array.`);
  }

  const configUrl = pathToFileURL(configPath);
  const roots = new Map();
  for (const pkg of config.packages) {
    if (typeof pkg.name !== "string" || typeof pkg.rootUri !== "string") {
      throw new Error(`Invalid package entry in ${configPath}: expected name and rootUri strings.`);
    }
    if (roots.has(pkg.name)) {
      throw new Error(`Duplicate package location for ${pkg.name} in ${configPath}.`);
    }

    let rootUrl;
    try {
      rootUrl = new URL(pkg.rootUri, configUrl);
    } catch (error) {
      throw new Error(`Invalid rootUri for ${pkg.name} in ${configPath}: ${error.message}`);
    }
    if (rootUrl.protocol !== "file:") {
      throw new Error(`Unsupported rootUri protocol for ${pkg.name}: ${rootUrl.protocol}`);
    }
    roots.set(pkg.name, fileURLToPath(rootUrl));
  }
  return roots;
}

// ── Find LICENSE file for a package ──────────────────────────

function findLicenseText(name, version, packageRoots, pubCache) {
  // package_config.json is authoritative for path dependencies and also
  // handles hosted packages whose cache location differs from the default.
  const candidates = ["LICENSE", "LICENSE.md", "LICENSE.txt", "LICENCE", "COPYING"];
  const packageRoot = packageRoots.get(name);
  if (packageRoot) {
    for (const candidate of candidates) {
      const filePath = path.join(packageRoot, candidate);
      if (fs.existsSync(filePath) && fs.statSync(filePath).isFile()) {
        return fs.readFileSync(filePath, "utf-8").trim();
      }
    }
    // Do not accidentally report a stale hosted cache license for a local
    // package with the same name and version.
    return null;
  }

  const hostedDir = path.join(pubCache, "hosted", "pub.dev");
  const pkgDir = path.join(hostedDir, `${name}-${version}`);

  // Try common license filenames
  for (const candidate of candidates) {
    const filePath = path.join(pkgDir, candidate);
    if (fs.existsSync(filePath) && fs.statSync(filePath).isFile()) {
      return fs.readFileSync(filePath, "utf-8").trim();
    }
  }

  // Also check without version suffix (git/path deps)
  const altDir = path.join(hostedDir, name);
  if (fs.existsSync(altDir)) {
    for (const candidate of candidates) {
      const filePath = path.join(altDir, candidate);
      if (fs.existsSync(filePath) && fs.statSync(filePath).isFile()) {
        return fs.readFileSync(filePath, "utf-8").trim();
      }
    }
  }

  return null;
}

// ── Detect license type from text ────────────────────────────

function detectLicenseType(text) {
  if (!text) return "Unknown";
  const t = text.toLowerCase();
  if (t.includes("mit license") || t.includes("permission is hereby granted, free of charge")) return "MIT";
  if (t.includes("apache license") && t.includes("version 2.0")) return "Apache-2.0";
  if (t.includes("bsd 3-clause") || (t.includes("redistribution") && t.includes("3."))) return "BSD-3-Clause";
  if (t.includes("bsd 2-clause")) return "BSD-2-Clause";
  if (t.includes("mozilla public license")) return "MPL-2.0";
  if (t.includes("gnu lesser general public license")) return "LGPL";
  if (t.includes("gnu general public license")) return "GPL";
  if (t.includes("the unlicense")) return "Unlicense";
  if (t.includes("isc license")) return "ISC";
  return "Other";
}

const NOTICES_FILE = "THIRD_PARTY_NOTICES.txt";
const NATIVE_DEPS_DOC = "docs/NATIVE_DEPENDENCIES.md";
const FLUTTER_SDK_LICENSE_TEXT =
  "This package is distributed as part of the Flutter SDK. Flutter is licensed under a BSD-style license. See the Flutter SDK LICENSE file for the full license text.";

function writeThirdPartyNotices(licenses, outDir) {
  const lines = [
    "Dacx: Third-Party Notices",
    "==========================",
    "",
    "Dacx (run.rosie.dacx) is licensed under the GNU General Public License",
    "v3.0 only. The full license text is in the LICENSE file shipped with",
    "this distribution.",
    "",
    "This file lists open-source components used in or with Dacx. For bundled",
    "native runtimes (libmpv, media_kit binaries, Flutter engine), see:",
    NATIVE_DEPS_DOC,
    "",
    "── Dart / Flutter package dependencies ──",
    "",
  ];

  for (const entry of licenses) {
    lines.push(`${entry.name}@${entry.version} (${entry.license})`);
    lines.push("─".repeat(72));
    if (entry.text) {
      lines.push(entry.text);
    } else {
      lines.push("(License text not found in the resolved package or pub cache.)");
    }
    lines.push("");
  }

  const outPath = path.join(outDir, NOTICES_FILE);
  fs.writeFileSync(outPath, `${lines.join("\n")}\n`, "utf-8");
  return outPath;
}

// ── Main ─────────────────────────────────────────────────────

function main() {
  console.log("Collecting Dart/Flutter package licenses...\n");

  const pubCache = getPubCacheDir();
  console.log(`Pub cache: ${pubCache}`);

  const packageRoots = getPackageRoots();
  const deps = getDependencies();
  console.log(`Found ${deps.length} dependencies.\n`);

  // Skip dev/test SDK packages; include runtime SDK packages with a known SDK
  // license fallback so release notices do not report them as missing.
  const skippedSdkPackages = new Set(["flutter", "flutter_test", "flutter_web_plugins", "sky_engine", "flutter_driver"]);
  const licensedSdkPackages = new Set([
    "flutter_localizations",
    "fuchsia_remote_debug_protocol",
    "integration_test",
  ]);

  const licenses = [];
  let found = 0;
  let missing = 0;

  for (const { name, version } of deps) {
    if (name === "dacx" || skippedSdkPackages.has(name)) continue;

    if (licensedSdkPackages.has(name)) {
      found++;
      licenses.push({
        name,
        version,
        license: "BSD-3-Clause",
        text: FLUTTER_SDK_LICENSE_TEXT,
      });
      continue;
    }

    const text = findLicenseText(name, version, packageRoots, pubCache);
    const type = detectLicenseType(text);

    if (text) {
      found++;
      licenses.push({ name, version, license: type, text });
    } else {
      missing++;
      console.warn(`  ⚠ No LICENSE found for ${name}@${version}`);
      licenses.push({ name, version, license: "Unknown", text: null });
    }
  }

  // Sort alphabetically
  licenses.sort((a, b) => a.name.localeCompare(b.name));

  // Write output
  const outDir = path.join(root, "build");
  fs.mkdirSync(outDir, { recursive: true });
  const outPath = path.join(outDir, "licenses.json");
  fs.writeFileSync(outPath, JSON.stringify(licenses, null, 2));

  const noticesPath = writeThirdPartyNotices(licenses, outDir);

  console.log(`\n✔ ${found} licenses found, ${missing} missing.`);
  console.log(`  Output: ${path.relative(root, outPath)}`);
  console.log(`  Output: ${path.relative(root, noticesPath)}`);

  // Also print a summary table
  console.log("\n  Package                          License");
  console.log("  " + "─".repeat(50));
  for (const entry of licenses) {
    const pkg = `${entry.name}@${entry.version}`.padEnd(35);
    console.log(`  ${pkg}${entry.license}`);
  }
}

main();
