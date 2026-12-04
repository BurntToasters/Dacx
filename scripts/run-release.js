#!/usr/bin/env node
// npm run release:<win|mac|linux> [-- --skip-check]
// --skip-check sets FORCE_UPLOAD=1 for the draft/build/upload continuation only,
// as in Zinnia and ROSI. Preparation (including test:all) runs without it.
// See run-release.failures.md.
import { spawnSync } from "node:child_process";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { isDirectExecution } from "./direct-execution.js";

const root = path.dirname(path.dirname(fileURLToPath(import.meta.url)));

const PLATFORMS = Object.freeze({
  win: { prepare: ["release:prepare"], continueScript: "release:win:continue" },
  mac: { prepare: ["check:mac:toolchain", "release:prepare"], continueScript: "release:mac:continue" },
  linux: { prepare: ["release:prepare"], continueScript: "release:linux:continue" },
});
const KNOWN_FLAGS = new Set(["--skip-check"]);
const USAGE = `Usage: node scripts/run-release.js <${Object.keys(PLATFORMS).join("|")}> [--skip-check]`;

export function parseReleaseArgs(argv) {
  const flags = argv.filter((arg) => arg.startsWith("-"));
  const unknown = flags.filter((flag) => !KNOWN_FLAGS.has(flag));
  if (unknown.length > 0) throw new Error(`Unknown release flag: ${unknown.join(", ")}\n${USAGE}`);
  const platforms = argv.filter((arg) => !arg.startsWith("-"));
  if (platforms.length !== 1 || !Object.hasOwn(PLATFORMS, platforms[0])) throw new Error(USAGE);
  return { platform: platforms[0], skipCheck: flags.includes("--skip-check"), ...PLATFORMS[platforms[0]] };
}

// Under npm, run npm's own CLI with Node: Windows cannot spawn npm.cmd without a shell.
function npmInvocation(env) {
  const execPath = env.npm_execpath ?? "";
  if (/\.[cm]?js$/i.test(execPath)) return { command: process.execPath, prefix: [execPath], shell: false };
  return process.platform === "win32"
    ? { command: "npm.cmd", prefix: [], shell: true }
    : { command: "npm", prefix: [], shell: false };
}

function runNpm(script, envOverrides = {}) {
  const env = { ...process.env, ...envOverrides };
  const { command, prefix, shell } = npmInvocation(env);
  const result = spawnSync(command, [...prefix, "run", script], { cwd: root, env, stdio: "inherit", shell });
  if (result.error) throw result.error;
  if (result.status !== 0) process.exit(result.status ?? 1);
}

export function main(argv = process.argv.slice(2), runner = runNpm) {
  const { skipCheck, prepare, continueScript } = parseReleaseArgs(argv);
  for (const script of prepare) runner(script);
  if (skipCheck) console.warn("--skip-check: FORCE_UPLOAD=1 for the draft commit check.");
  runner(continueScript, skipCheck ? { FORCE_UPLOAD: "1" } : {});
}

if (isDirectExecution(import.meta.url)) {
  try {
    main();
  } catch (error) {
    console.error(error.message);
    process.exit(1);
  }
}
