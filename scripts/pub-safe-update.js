#!/usr/bin/env node
/**
 * Upgrades Dart packages but refuses versions published less than 72 hours ago.
 * Pub has no native cooldown yet. Once dart-lang/pub#4831 ships in the pinned
 * SDK, replace this script with `policies: cooldown` in pubspec.yaml.
 *
 * Failure list: pub-safe-update.failures.md.
 */
import { randomUUID } from "node:crypto";
import fs from "node:fs";
import { createServer } from "node:http";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import crossSpawn from "cross-spawn";
import { isDirectExecution } from "./direct-execution.js";

export const MIN_PUBLISH_AGE_MS = 72 * 60 * 60 * 1000;
const PUB_DEV = "https://pub.dev";
const projectRoot = path.dirname(path.dirname(fileURLToPath(import.meta.url)));

export function parseArguments(argv) {
  const options = { allowYoung: new Set(), reason: "", dryRun: false };
  for (let index = 0; index < argv.length; index += 1) {
    const [name, inline] = argv[index].split(/=(.*)/s);
    if (name === "--dry-run") {
      options.dryRun = true;
    } else if (name === "--allow-young") {
      const value = inline ?? argv[++index] ?? "";
      if (!/^\w+@\d\S*$/.test(value)) {
        throw new Error(`--allow-young needs package@version, got "${value}"`);
      }
      options.allowYoung.add(value);
    } else if (name === "--reason") {
      options.reason = (inline ?? argv[++index] ?? "").trim();
    } else {
      throw new Error(`Unknown option: ${argv[index]}`);
    }
  }
  if (options.allowYoung.size > 0 && !options.reason) {
    throw new Error("--allow-young needs --reason \"...\"");
  }
  return options;
}

function run(command, args, { capture = false, ...options }) {
  return new Promise((resolve, reject) => {
    const child = crossSpawn(command, args, {
      stdio: ["ignore", capture ? "pipe" : "inherit", "inherit"],
      windowsHide: true,
      ...options,
    });
    let output = "";
    child.stdout?.setEncoding("utf8").on("data", (chunk) => (output += chunk));
    child.on("error", reject);
    child.on("close", (code) => {
      if (code === 0) resolve(output);
      else {
        const message = `${path.basename(command)} ${args.join(" ")} exited with ${code}`;
        reject(Object.assign(new Error(message), { exitCode: code }));
      }
    });
  });
}

/** Asks fvm for the pinned SDK, then uses its binaries directly. */
export async function resolveSdk(root = projectRoot) {
  const pinned = JSON.parse(fs.readFileSync(path.join(root, ".fvmrc"), "utf8")).flutter;
  const output = await run("fvm", ["flutter", "--version", "--machine"], { cwd: root, capture: true });
  // fvm can print its own notices around the JSON.
  const { flutterRoot, frameworkVersion } = JSON.parse(
    output.slice(output.indexOf("{"), output.lastIndexOf("}") + 1),
  );
  if (frameworkVersion !== pinned) {
    throw new Error(`fvm resolved Flutter ${frameworkVersion}, .fvmrc pins ${pinned}; run npm run setup:flutter`);
  }
  const windows = process.platform === "win32";
  return {
    version: frameworkVersion,
    flutterRoot,
    dart: path.join(flutterRoot, "bin", "cache", "dart-sdk", "bin", windows ? "dart.exe" : "dart"),
    flutter: path.join(flutterRoot, "bin", windows ? "flutter.bat" : "flutter"),
  };
}

function parseLock(text) {
  const packages = new Map();
  let inPackages = false;
  let current;
  for (const line of text.split(/\r?\n/)) {
    if (/^\S/.test(line)) {
      inPackages = line === "packages:";
      continue;
    }
    if (!inPackages || !line) continue;
    const name = line.match(/^ {2}(\w+):$/)?.[1];
    if (name) {
      current = {};
      packages.set(name, current);
      continue;
    }
    const field = line.match(/^ {4,6}([a-z\d-]+):(?: (.*))?$/);
    if (!current || !field) throw new Error(`Cannot parse pubspec.lock line: ${line}`);
    current[field[1]] = (field[2] ?? "").replace(/^"(.*)"$/, "$1");
  }
  for (const [name, { source, version }] of packages) {
    if (!version || !["hosted", "sdk", "path", "git"].includes(source)) {
      throw new Error(`Unsupported pubspec.lock entry: ${name}`);
    }
  }
  return packages;
}

const isOldEnough = (published, now) =>
  Number.isFinite(published) && now - published >= MIN_PUBLISH_AGE_MS;

const describeAge = (published, now) =>
  Number.isFinite(published)
    ? `${((now - published) / 86_400_000).toFixed(1)} days old`
    : "publish time unknown";

/** Serves the registry's package listings without versions that are too young. */
async function startAgeFilter({ registryUrl, baseline, allowYoung, now }) {
  const published = new Map();
  const hidden = new Map();
  const errors = [];

  async function respond(pathname) {
    const match = pathname.match(/^\/api\/packages\/(\w+)(\/advisories)?$/);
    if (!match) return { status: 404, body: "{}" };
    const upstream = await fetch(registryUrl + pathname, {
      headers: { accept: "application/vnd.pub.v2+json" },
      signal: AbortSignal.timeout(30_000),
    });
    const body = await upstream.text();
    if (!upstream.ok && upstream.status !== 404) throw new Error(`HTTP ${upstream.status}`);
    const [, name, advisories] = match;
    if (!upstream.ok || advisories) return { status: upstream.status, body };

    const listing = JSON.parse(body);
    const young = [];
    listing.versions = listing.versions.filter((entry) => {
      const key = `${name}@${entry.version}`;
      const time = Date.parse(entry.published);
      published.set(key, time);
      const visible =
        baseline.get(name)?.version === entry.version || allowYoung.has(key) || isOldEnough(time, now);
      if (!visible) young.push(entry.version);
      return visible;
    });
    if (young.length > 0) hidden.set(name, young);
    listing.latest = listing.versions.at(-1);
    return { status: 200, body: JSON.stringify(listing) };
  }

  const server = createServer(async (request, response) => {
    const { pathname } = new URL(request.url, "http://localhost");
    try {
      const { status, body } = await respond(pathname);
      response.writeHead(status, { "content-type": "application/vnd.pub.v2+json" }).end(body);
    } catch (error) {
      errors.push(`${pathname}: ${error.message}`);
      response.writeHead(502).end();
    }
  });
  await new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(0, "127.0.0.1", resolve);
  });
  return {
    url: `http://127.0.0.1:${server.address().port}`,
    published,
    hidden,
    errors,
    close() {
      server.closeAllConnections();
      server.close();
    },
  };
}

function prepareWorkspace({ root, workspace, lockText, baseline, registryUrl, proxyUrl }) {
  const copy = (relative) => {
    const target = path.join(workspace, relative);
    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.copyFileSync(path.join(root, relative), target);
  };
  copy("pubspec.yaml");
  if (fs.existsSync(path.join(root, "pubspec_overrides.yaml"))) copy("pubspec_overrides.yaml");
  for (const [name, entry] of baseline) {
    if (entry.source !== "path" || entry.relative !== "true") continue;
    if (path.normalize(entry.path).startsWith("..")) {
      throw new Error(`Path dependency ${name} is outside the project: ${entry.path}`);
    }
    copy(path.join(entry.path, "pubspec.yaml"));
  }
  fs.writeFileSync(
    path.join(workspace, "pubspec.lock"),
    lockText.replaceAll(`url: "${registryUrl}"`, `url: "${proxyUrl}"`),
  );
}

function assertSupportedRegistry(packages, registryUrl) {
  for (const [name, { source, url }] of packages) {
    if (source === "hosted" && url !== registryUrl) {
      throw new Error(`${name} comes from ${url}; only ${registryUrl} is supported`);
    }
  }
}

function validateCandidate({ baseline, candidate, published, allowYoung, now }) {
  const changes = [];
  const violations = [];
  for (const [name, next] of candidate) {
    const previous = baseline.get(name);
    const same = previous?.source === next.source && previous.version === next.version;
    if (next.source === "git") {
      if (!same || previous.url !== next.url || previous["resolved-ref"] !== next["resolved-ref"]) {
        violations.push(`${name}: Git dependency moved to a new commit; pin its ref to a commit SHA`);
      }
      continue;
    }
    if (next.source !== "hosted") continue;
    if (same) {
      if (previous.sha256 !== next.sha256) violations.push(`${name} ${next.version}: archive hash changed`);
      continue;
    }
    const key = `${name}@${next.version}`;
    const time = published.get(key);
    if (!published.has(key)) {
      violations.push(`${name} ${next.version}: publish age was never checked`);
    } else if (!allowYoung.has(key) && !isOldEnough(time, now)) {
      violations.push(`${name} ${next.version}: ${describeAge(time, now)}`);
    }
    changes.push(
      `  ${name} ${previous?.version ?? "(new)"} -> ${next.version} (${describeAge(time, now)}` +
        `${allowYoung.has(key) ? ", override" : ""})`,
    );
  }
  if (violations.length > 0) throw new Error(`Blocked packages:\n  ${violations.join("\n  ")}`);
  return changes;
}

function describeHidden({ hidden, published }, now) {
  return [...hidden].map(([name, versions]) => {
    const version = versions.at(-1);
    return `  ${name} ${version} (${describeAge(published.get(`${name}@${version}`), now)})`;
  });
}

function acquireLock(root) {
  const lockPath = path.join(root, ".pub-safe-update.lock");
  try {
    fs.writeFileSync(lockPath, `${process.pid}\n`, { flag: "wx" });
  } catch (error) {
    if (error.code !== "EEXIST") throw error;
    throw new Error(`Another update holds ${lockPath}. Delete it if no update is running.`);
  }
  return () => fs.rmSync(lockPath, { force: true });
}

function replaceFile(target, contents) {
  const temporary = `${target}.${randomUUID()}.tmp`;
  try {
    fs.writeFileSync(temporary, contents, { flag: "wx" });
    fs.renameSync(temporary, target);
  } finally {
    fs.rmSync(temporary, { force: true });
  }
}

async function resolveCandidate({ root, registryUrl, allowYoung, now, env, sdk, temporaryRoot, lockText, log }) {
  const baseline = parseLock(lockText);
  assertSupportedRegistry(baseline, registryUrl);
  const temporary = fs.mkdtempSync(path.join(temporaryRoot, "pub-safe-update-"));
  let filter;
  try {
    filter = await startAgeFilter({ registryUrl, baseline, allowYoung, now });
    const workspace = path.join(temporary, "workspace");
    prepareWorkspace({ root, workspace, lockText, baseline, registryUrl, proxyUrl: filter.url });
    try {
      await run(sdk.dart, ["pub", "upgrade"], {
        cwd: workspace,
        env: {
          ...env,
          FLUTTER_ROOT: sdk.flutterRoot,
          PUB_CACHE: path.join(temporary, "cache"),
          PUB_HOSTED_URL: filter.url,
        },
      });
    } catch (error) {
      // Pub exits with 1 when solving fails; other codes are network or archive errors.
      const young = error.exitCode === 1 ? describeHidden(filter, now) : [];
      throw new Error(
        [
          error.message,
          ...filter.errors,
          ...(young.length > 0
            ? [
                "Hidden because they are younger than 72 hours:",
                ...young,
                'To accept one: npm run update:pub -- --allow-young package@version --reason "..."',
              ]
            : []),
        ].join("\n"),
      );
    }
    const text = fs
      .readFileSync(path.join(workspace, "pubspec.lock"), "utf8")
      .replaceAll(`url: "${filter.url}"`, `url: "${registryUrl}"`);
    if (text.includes(filter.url)) throw new Error("Proxy URL leaked into pubspec.lock");
    const candidate = parseLock(text);
    assertSupportedRegistry(candidate, registryUrl);
    const changes = validateCandidate({ baseline, candidate, published: filter.published, allowYoung, now });
    const young = describeHidden(filter, now);
    log(changes.length > 0 ? `Package changes:\n${changes.join("\n")}` : "No package changes.");
    if (young.length > 0) log(`Held back, younger than 72 hours:\n${young.join("\n")}`);
    return text;
  } finally {
    filter?.close();
    fs.rmSync(temporary, { recursive: true, force: true, maxRetries: 5 });
  }
}

export async function safeUpdate({
  root = projectRoot,
  registryUrl = PUB_DEV,
  allowYoung = new Set(),
  reason = "",
  dryRun = false,
  now = Date.now(),
  env = process.env,
  sdk,
  temporaryRoot = os.tmpdir(),
  log = console.log,
} = {}) {
  const releaseLock = acquireLock(root);
  // Ctrl+C also stops the child process; staying alive lets `finally` clean up.
  const onInterrupt = () => {};
  process.on("SIGINT", onInterrupt);
  try {
    const lockPath = path.join(root, "pubspec.lock");
    const original = fs.readFileSync(lockPath);
    const tools = sdk ?? (await resolveSdk(root));
    const candidate = await resolveCandidate({
      root, registryUrl, allowYoung, now, env, sdk: tools, temporaryRoot, log,
      lockText: original.toString("utf8"),
    });
    if (reason) log(`Override reason: ${reason}`);
    if (dryRun) {
      log("Dry run: pubspec.lock was not changed.");
      return;
    }
    if (!fs.readFileSync(lockPath).equals(original)) {
      throw new Error("pubspec.lock changed while the update ran; keeping that edit");
    }
    replaceFile(lockPath, candidate);
    try {
      await run(tools.flutter, ["pub", "get", "--enforce-lockfile"], {
        cwd: root,
        env: { ...env, PUB_HOSTED_URL: registryUrl },
      });
    } catch (error) {
      if (fs.readFileSync(lockPath, "utf8") !== candidate) throw error;
      replaceFile(lockPath, original);
      throw new Error(`${error.message}\nVerification failed; the previous pubspec.lock was restored.`);
    }
  } finally {
    process.off("SIGINT", onInterrupt);
    releaseLock();
  }
}

if (isDirectExecution(import.meta.url)) {
  try {
    await safeUpdate(parseArguments(process.argv.slice(2)));
  } catch (error) {
    console.error(`pub-safe-update: ${error.message}`);
    process.exitCode = 1;
  }
}
