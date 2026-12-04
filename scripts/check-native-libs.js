#!/usr/bin/env node
import path from "node:path";
import { fileURLToPath } from "node:url";
import { resolveLibmpvFiles } from "./get-libmpv.js";
import { checkWindowsLibmpvDirectory } from "./stage-windows-libmpv.js";

export function checkWindowsLibmpvStage(stageDir, resolved) {
  return checkWindowsLibmpvDirectory(stageDir, resolved, { allowExtras: true });
}

export function checkWindowsLibmpvRuntime(runtimeDir, resolved) {
  return checkWindowsLibmpvDirectory(runtimeDir, resolved, { runtimeOnly: true });
}

export function runWindowsMsiAfterLibmpvCheck(stageDir, runtimeDir, resolved, createMsi) {
  const stage = checkWindowsLibmpvStage(stageDir, resolved);
  const runtime = checkWindowsLibmpvRuntime(runtimeDir, resolved);
  const failures = [
    ...stage.failures.map((failure) => `build staging: ${failure}`),
    ...runtime.failures.map((failure) => `runtime bundle: ${failure}`),
  ];
  if (failures.length > 0) {
    throw new Error(`Refusing MSI creation because pinned Windows libmpv verification failed:\n${failures.join("\n")}`);
  }
  if (typeof createMsi !== "function") throw new Error("MSI creation callback is required.");
  return createMsi();
}

async function main(argv = process.argv.slice(2)) {
  if (argv.includes("--help") || argv.includes("-h")) {
    console.log("Usage: node scripts/check-native-libs.js [stage-directory] [runtime-directory]");
    console.log("Checks the build stage and Release bundle against resolveLibmpvFiles('win-x64').");
    return;
  }
  const root = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
  const stageDir = path.resolve(argv[0] || path.join(root, "build", "windows", "x64", "libmpv"));
  const runtimeDir = path.resolve(argv[1] || path.join(root, "build", "windows", "x64", "runner", "Release"));
  const resolved = await resolveLibmpvFiles("win-x64", { rootDir: root });
  const stage = checkWindowsLibmpvStage(stageDir, resolved);
  const runtime = checkWindowsLibmpvRuntime(runtimeDir, resolved);
  const failures = [...stage.failures, ...runtime.failures];
  if (failures.length) {
    for (const failure of failures) console.error(failure);
    process.exitCode = 1;
    return;
  }
  console.log(`Native Windows libmpv OK: ${resolved.version} ${resolved.commit}`);
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main().catch((error) => {
    console.error(`Windows native library check failed: ${error.message}`);
    process.exitCode = 1;
  });
}
