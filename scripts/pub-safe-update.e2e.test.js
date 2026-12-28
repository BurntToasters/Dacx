// Runs the real pinned Dart and Flutter tools against a local fake package
// registry. Failure list: pub-safe-update.failures.md.
import assert from "node:assert/strict";
import { execFile, spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import fs from "node:fs";
import { createServer } from "node:http";
import os from "node:os";
import path from "node:path";
import test, { after, before } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { promisify } from "node:util";
import { MIN_PUBLISH_AGE_MS, resolveSdk, safeUpdate } from "./pub-safe-update.js";

const root = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const script = path.join(root, "scripts", "pub-safe-update.js");
const artifactDir = path.join(root, "test-results", "pub-safe-update");
const NOW = Date.parse("2026-06-15T12:00:00Z");
const DAY = 24 * 60 * 60 * 1000;
const OLD = NOW - 100 * DAY;
const YOUNG = NOW - DAY;
const report = { minimumAgeHours: MIN_PUBLISH_AGE_MS / 3_600_000, scenarios: [] };
let sandbox;
let sdk;

function command(name, args, cwd) {
  const result = spawnSync(name, args, {
    cwd,
    encoding: "utf8",
    env: { ...process.env, COPYFILE_DISABLE: "1" },
  });
  assert.equal(result.status, 0, `${name} ${args.join(" ")}\n${result.error ?? result.stderr}`);
  return result.stdout.trim();
}

function packArchive(name, version, dependencies, marker) {
  const directory = fs.mkdtempSync(path.join(sandbox, "pkg-"));
  const pubspec = { name, version, environment: { sdk: "^3.0.0" }, dependencies };
  fs.mkdirSync(path.join(directory, "lib"));
  fs.writeFileSync(path.join(directory, "pubspec.yaml"), JSON.stringify(pubspec));
  fs.writeFileSync(path.join(directory, "lib", `${name}.dart`), `// ${marker}\n`);
  command("tar", ["-czf", "package.tgz", "pubspec.yaml", "lib"], directory);
  return { pubspec, bytes: fs.readFileSync(path.join(directory, "package.tgz")) };
}

// catalog: { name: [[version, publishedMs | null, dependencies]] }
async function startRegistry(catalog) {
  const packages = new Map();
  for (const [name, versions] of Object.entries(catalog)) {
    packages.set(
      name,
      versions.map(([version, published, dependencies = {}]) => ({
        version,
        published,
        ...packArchive(name, version, dependencies, "original"),
      })),
    );
  }
  const registry = { onListing: () => {}, respond: null, tamperRepeatsOf: null };
  const server = createServer((request, response) => {
    const { pathname } = new URL(request.url, "http://localhost");
    const [, kind, name, file] = pathname.match(/^\/(api\/packages|archives)\/([^/]+)(?:\/(.+))?$/) ?? [];
    const versions = packages.get(name);
    if (!versions) return response.writeHead(404).end("{}");
    if (kind === "archives") {
      const entry = versions.find(({ version }) => version === file);
      const repeated = registry.tamperRepeatsOf?.has(pathname);
      registry.tamperRepeatsOf?.add(pathname);
      const bytes = repeated
        ? packArchive(name, file, entry.pubspec.dependencies, "tampered").bytes
        : entry.bytes;
      return response.writeHead(200).end(bytes);
    }
    if (file === "advisories") {
      return response.writeHead(200).end('{"advisories":[],"advisoriesUpdated":"1970-01-01T00:00:00.000"}');
    }
    registry.onListing(name);
    if (registry.respond) return response.writeHead(registry.respond.status).end(registry.respond.body);
    const listing = versions.map(({ version, published, pubspec, bytes }) => ({
      version,
      pubspec,
      archive_url: `${registry.url}/archives/${name}/${version}`,
      archive_sha256: createHash("sha256").update(bytes).digest("hex"),
      ...(published === null ? {} : { published: new Date(published).toISOString() }),
    }));
    response.writeHead(200, { "content-type": "application/vnd.pub.v2+json" });
    return response.end(JSON.stringify({ name, latest: listing.at(-1), versions: listing }));
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  registry.url = `http://127.0.0.1:${server.address().port}`;
  registry.close = () => {
    server.closeAllConnections();
    server.close();
  };
  return registry;
}

const catalog = {
  alpha: [
    ["1.0.0", OLD],
    ["1.1.0", NOW - 10 * DAY, { beta: "^1.0.0" }],
    ["1.2.0", YOUNG, { beta: "^1.0.0" }],
  ],
  beta: [["1.0.0", OLD], ["1.0.1", YOUNG]],
  gamma: [["1.0.0", OLD], ["1.1.0", YOUNG]],
  delta: [["1.0.0", OLD], ["1.1.0", null]],
  epsilon: [
    ["1.0.0", OLD],
    ["1.0.1", NOW - MIN_PUBLISH_AGE_MS],
    ["1.0.2", NOW - MIN_PUBLISH_AGE_MS + 1000],
  ],
};
const startingVersions = { alpha: "1.0.0", gamma: "1.1.0", delta: "1.0.0", epsilon: "1.0.0" };
const caret = Object.fromEntries(Object.keys(startingVersions).map((name) => [name, "^1.0.0"]));

async function scenario(name, run, { start = startingVersions, extra = {} } = {}) {
  const entry = { name, passed: false };
  report.scenarios.push(entry);
  const registry = await startRegistry(catalog);
  const project = fs.mkdtempSync(path.join(sandbox, "project-"));
  const temporary = fs.mkdtempSync(path.join(sandbox, "tmp-"));
  const env = {
    ...process.env,
    PUB_CACHE: path.join(project, ".cache"),
    PUB_HOSTED_URL: registry.url,
    PUB_MAX_HTTP_RETRIES: "1",
  };
  const lockPath = path.join(project, "pubspec.lock");
  const write = (dependencies) =>
    fs.writeFileSync(
      path.join(project, "pubspec.yaml"),
      JSON.stringify({
        name: "fixture",
        publish_to: "none",
        environment: { sdk: "^3.0.0" },
        dependencies: { local_pkg: { path: "libs/local_pkg" }, ...extra, ...dependencies },
      }),
    );
  const lock = () => fs.readFileSync(lockPath, "utf8");
  const log = [];
  try {
    fs.mkdirSync(path.join(project, "libs", "local_pkg"), { recursive: true });
    fs.writeFileSync(
      path.join(project, "libs", "local_pkg", "pubspec.yaml"),
      JSON.stringify({ name: "local_pkg", version: "1.0.0", environment: { sdk: "^3.0.0" } }),
    );
    write(start);
    await promisify(execFile)(sdk.dart, ["pub", "get"], { cwd: project, env });
    write(caret);
    const update = (options = {}) =>
      safeUpdate({
        root: project,
        registryUrl: registry.url,
        now: NOW,
        env,
        sdk,
        temporaryRoot: temporary,
        log: (line) => log.push(line),
        ...options,
      });
    const rejectsUnchanged = async (pattern, options) => {
      const original = lock();
      await assert.rejects(update(options), pattern);
      assert.equal(lock(), original, "lockfile changed after a failed update");
    };
    await run({ registry, project, lock, lockPath, write, update, rejectsUnchanged, log });
    assert.deepEqual(fs.readdirSync(temporary), [], "temporary workspace left behind");
    assert.equal(fs.existsSync(path.join(project, ".pub-safe-update.lock")), false);
    entry.passed = true;
  } catch (error) {
    entry.error = error.message;
    throw error;
  } finally {
    entry.log = log;
    entry.locked = fs.existsSync(lockPath) ? versionsIn(lock()) : null;
    registry.close();
  }
}

function versionsIn(text) {
  return Object.fromEntries(
    [...text.matchAll(/^ {2}(\w+):\n(?: {4,}.*\n)*? {4}version: "(.+)"/gm)].map(([, name, version]) => [name, version]),
  );
}

before(async () => {
  fs.rmSync(artifactDir, { recursive: true, force: true });
  fs.mkdirSync(artifactDir, { recursive: true });
  sandbox = fs.mkdtempSync(path.join(os.tmpdir(), "dacx-pub-safe-update-"));
  sdk = await resolveSdk(root);
});

after(() => {
  report.sdk = sdk?.version;
  report.passed = report.scenarios.length > 0 && report.scenarios.every(({ passed }) => passed);
  fs.writeFileSync(path.join(artifactDir, "report.json"), `${JSON.stringify(report, null, 2)}\n`);
  fs.rmSync(sandbox, { recursive: true, force: true });
});

test("uses the Flutter SDK pinned in .fvmrc", () => {
  const pinned = JSON.parse(fs.readFileSync(path.join(root, ".fvmrc"), "utf8")).flutter;
  assert.equal(sdk.version, pinned);
});

test("upgrades to the newest versions that are at least 72 hours old", () =>
  scenario("gated upgrade", async ({ registry, lock, update, log }) => {
    await update();
    const updated = lock();
    assert.deepEqual(versionsIn(updated), {
      alpha: "1.1.0",
      beta: "1.0.0",
      delta: "1.0.0",
      epsilon: "1.0.1",
      gamma: "1.1.0",
      local_pkg: "1.0.0",
    });
    const urls = new Set([...updated.matchAll(/url: "(.+)"/g)].map(([, url]) => url));
    assert.deepEqual([...urls], [registry.url]);
    assert.match(log.join("\n"), /alpha 1\.2\.0/);
    await update();
    assert.equal(lock(), updated, "second run is not idempotent");
  }));

test("dry run leaves the lockfile alone", () =>
  scenario("dry run", async ({ lock, update, log }) => {
    const original = lock();
    await update({ dryRun: true });
    assert.equal(lock(), original);
    assert.match(log.join("\n"), /alpha 1\.0\.0 -> 1\.1\.0/);
  }));

test("an override admits one exact version and nothing else", () =>
  scenario("exact override", async ({ lock, update }) => {
    await update({ allowYoung: new Set(["alpha@1.2.0"]), reason: "security fix" });
    assert.equal(versionsIn(lock()).alpha, "1.2.0");
    assert.equal(versionsIn(lock()).beta, "1.0.0");
    assert.equal(versionsIn(lock()).epsilon, "1.0.1");
  }));

test("fails when only a young version satisfies pubspec.yaml", () =>
  scenario("young version required", async ({ write, rejectsUnchanged }) => {
    write({ ...caret, alpha: "^1.2.0" });
    await rejectsUnchanged(/alpha 1\.2\.0[\s\S]*--allow-young/);
  }));

test("fails closed on registry errors", () =>
  scenario("registry errors", async ({ registry, rejectsUnchanged }) => {
    registry.respond = { status: 500, body: "down" };
    await rejectsUnchanged(/HTTP 500/);
    registry.respond = { status: 200, body: "not json" };
    await rejectsUnchanged(/JSON/);
  }));

test("restores the old lockfile when a downloaded archive does not match", () =>
  scenario("tampered archive", async ({ registry, rejectsUnchanged }) => {
    // The first download is the check; the second is the real install.
    registry.tamperRepeatsOf = new Set();
    await rejectsUnchanged(/restored/);
  }));

test("keeps a lockfile edit made while the update runs", () =>
  scenario("concurrent edit", async ({ registry, lock, lockPath, update }) => {
    const edited = `${lock()}# edited\n`;
    registry.onListing = () => fs.writeFileSync(lockPath, edited);
    await assert.rejects(update(), /changed while/);
    assert.equal(lock(), edited);
  }));

test("refuses to run beside another update and keeps its lock", () =>
  scenario("concurrent update", async ({ project, rejectsUnchanged }) => {
    const guard = path.join(project, ".pub-safe-update.lock");
    fs.writeFileSync(guard, "other run\n");
    await rejectsUnchanged(/Another/);
    assert.equal(fs.readFileSync(guard, "utf8"), "other run\n");
    fs.rmSync(guard);
  }));

test("blocks packages that bypass the proxy or use another registry", () =>
  scenario("registry bypass", async ({ registry, write, lock, lockPath, rejectsUnchanged }) => {
    write({ ...caret, alpha: { hosted: registry.url, version: "^1.0.0" } });
    await rejectsUnchanged(/alpha 1\.2\.0: publish age was never checked/);
    write(caret);
    fs.writeFileSync(lockPath, lock().replaceAll(registry.url, "https://packages.example"));
    await rejectsUnchanged(/packages\.example/);
  }));

test("blocks a Git dependency that moves to a new commit", async () => {
  const repository = fs.mkdtempSync(path.join(sandbox, "git-"));
  const commit = (message) => {
    fs.writeFileSync(
      path.join(repository, "pubspec.yaml"),
      JSON.stringify({ name: "git_pkg", version: "1.0.0", description: message, environment: { sdk: "^3.0.0" } }),
    );
    command("git", ["add", "."], repository);
    command("git", ["-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false",
      "commit", "-qm", message], repository);
  };
  command("git", ["init", "-q", "-b", "main"], repository);
  commit("first");
  const url = pathToFileURL(repository).href;
  await scenario(
    "git dependency",
    async ({ update, rejectsUnchanged }) => {
      await update();
      commit("second");
      await rejectsUnchanged(/git_pkg[\s\S]*commit/);
    },
    { extra: { git_pkg: { git: { url, ref: "main" } } } },
  );
});

test("rejects bad command lines before doing any work", () => {
  for (const [args, pattern] of [
    [["--allow-young", "alpha@1.2.0"], /--reason/],
    [["--allow-young", "alpha", "--reason", "x"], /package@version/],
    [["--alow-young", "alpha@1.2.0"], /Unknown option/],
  ]) {
    const result = spawnSync(process.execPath, [script, ...args], { cwd: root, encoding: "utf8" });
    assert.equal(result.status, 1, args.join(" "));
    assert.match(result.stderr, pattern);
  }
});

test("project entry points cannot resolve packages without the gate", () => {
  const { scripts } = JSON.parse(fs.readFileSync(path.join(root, "package.json"), "utf8"));
  for (const name of ["u", "u2"]) assert.match(scripts[name], /npm run update:pub/);
  for (const [name, value] of Object.entries(scripts)) assert.doesNotMatch(value, /pub upgrade/, name);
  for (const file of ["setup-flutter.js", "test-all.js"]) {
    assert.match(
      fs.readFileSync(path.join(root, "scripts", file), "utf8"),
      /["']pub["'], ["']get["'], ["']--enforce-lockfile["']/,
      file,
    );
  }
});
