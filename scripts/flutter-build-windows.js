#!/usr/bin/env node
import crossSpawn from "cross-spawn";
import { readdirSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { loadLocalDotEnv } from "./xcode-env.js";

loadLocalDotEnv();

const env = { ...process.env };
const skipWindowsCodeSigning = env.SKIP_WIN_CODESIGN?.trim() === "1";
const required = [
  "AZURE_CLIENT_ID",
  "AZURE_TENANT_ID",
  "AZURE_CLIENT_SECRET",
  "AZURE_ARTIFACT_SIGNING_ENDPOINT",
  "AZURE_ARTIFACT_SIGNING_ACCOUNT",
  "AZURE_ARTIFACT_SIGNING_PROFILE",
  "AZURE_ARTIFACT_SIGNING_PUBLISHER",
];
const missing = skipWindowsCodeSigning
  ? []
  : required.filter((name) => !env[name]?.trim());
if (process.platform !== "win32")
  throw new Error("Signed Windows builds must run on Windows.");
if (missing.length)
  throw new Error(
    `Missing Artifact Signing environment variables: ${missing.join(", ")}`,
  );
if (skipWindowsCodeSigning)
  console.warn(
    "[flutter-build-windows] SKIP_WIN_CODESIGN=1; producing unsigned Windows artifacts.",
  );
const publisher = skipWindowsCodeSigning
  ? ""
  : env.AZURE_ARTIFACT_SIGNING_PUBLISHER.trim();

const root = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const libmpvStage = path.join(root, "build", "windows", "x64", "libmpv");
const libmpvPreparation = crossSpawn.sync(
  process.execPath,
  [path.join(root, "scripts", "stage-windows-libmpv.js"), "--destination", libmpvStage],
  { stdio: "inherit", env, cwd: root },
);
if (libmpvPreparation.error) throw libmpvPreparation.error;
if ((libmpvPreparation.status ?? 1) !== 0) process.exit(libmpvPreparation.status ?? 1);

const flutterArgs = [
  "flutter",
  "build",
  "windows",
  "--release",
  `--dart-define=DACX_WINDOWS_SIGNER_PUBLISHER=${publisher}`,
];

const result = crossSpawn.sync("fvm", flutterArgs, {
  stdio: "inherit",
  env,
});

if (result.error) {
  console.error(`Failed to launch flutter: ${result.error.message}`);
  process.exit(1);
}
if (result.status !== 0) process.exit(result.status ?? 1);

if (skipWindowsCodeSigning) process.exit(0);

const releaseDir = path.join(
  root,
  "build",
  "windows",
  "x64",
  "runner",
  "Release",
);
const executables = readdirSync(releaseDir, { withFileTypes: true })
  .filter((entry) => entry.isFile() && entry.name.toLowerCase().endsWith(".exe"))
  .map((entry) => path.join(releaseDir, entry.name));
if (!executables.length)
  throw new Error(`No Windows runtime executables found under ${releaseDir}`);

for (const executable of executables) {
  console.log(`[flutter-build-windows] Signing runtime: ${executable}`);
  const sign = crossSpawn.sync(
    "powershell.exe",
    [
      "-NoProfile",
      "-NonInteractive",
      "-ExecutionPolicy",
      "Bypass",
      "-File",
      path.join(root, "scripts", "windows-artifact-sign.ps1"),
      "-FilePath",
      executable,
    ],
    { stdio: "inherit", env },
  );
  if (sign.error) throw sign.error;
  if (sign.status !== 0) process.exit(sign.status ?? 1);
}
