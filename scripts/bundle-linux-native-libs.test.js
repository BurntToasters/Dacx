import assert from "node:assert/strict";
import crypto from "node:crypto";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { buildChecksumsManifest, checksumsPath, resolveLibmpvFiles } from "./get-libmpv.js";
import { stageLinuxLibmpv } from "./stage-linux-libmpv.js";

import {
  assertLibmpvVendored,
  collectCopyPlan,
  ensureBinaryLibRpath,
  isSystemLib,
  ensureBinaryRpath,
  parseLddOutput,
  stageResolvedLinuxLibmpv,
  vendorLinuxNativeLibs,
} from "./bundle-linux-native-libs.js";

const repoRoot = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const packageVersion = JSON.parse(
  fs.readFileSync(path.join(repoRoot, "package.json"), "utf8"),
).version;

function sha256(value) {
  return crypto.createHash("sha256").update(value).digest("hex");
}

function directoryFingerprint(root) {
  const entries = [];
  function visit(directory, relative = "") {
    for (const entry of fs.readdirSync(directory, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name))) {
      const name = relative ? `${relative}/${entry.name}` : entry.name;
      const absolute = path.join(directory, entry.name);
      const stat = fs.lstatSync(absolute);
      if (stat.isSymbolicLink()) entries.push(`${name}\0symlink\0${fs.readlinkSync(absolute)}`);
      else if (stat.isDirectory()) {
        entries.push(`${name}\0directory`);
        visit(absolute, name);
      } else entries.push(`${name}\0file\0${sha256(fs.readFileSync(absolute))}`);
    }
  }
  visit(root);
  return sha256(entries.join("\n"));
}

async function resolveRealLinuxLibmpvFixture(root) {
  const payloadDir = path.join(root, "real-builder-payload");
  fs.mkdirSync(payloadDir, { recursive: true });
  const payload = {
    "libmpv.so.2": "verified linux-x64 libmpv 9.0.2 fixture\n",
    "include/mpv/client.h": "#define MPV_CLIENT_API_VERSION MPV_MAKE_VERSION(2, 6)\n",
    "include/mpv/render.h": "/* fixture render header */\n",
    "include/mpv/render_gl.h": "/* fixture render_gl header */\n",
    "include/mpv/render_d3d11.h": "/* fixture render_d3d11 header */\n",
    "include/mpv/stream_cb.h": "/* fixture stream_cb header */\n",
    "DISTRIBUTION.md": "fixture distribution notice\n",
    "COPYING.LGPLv2.1": "fixture LGPL notice\n",
    Copyright: "fixture copyright notice\n",
    "THIRD-PARTY-NOTICES.txt": "fixture third-party notice\n",
  };
  for (const [relative, contents] of Object.entries(payload)) {
    const destination = path.join(payloadDir, ...relative.split("/"));
    fs.mkdirSync(path.dirname(destination), { recursive: true });
    fs.writeFileSync(destination, contents);
  }
  const fixedMtime = new Date("2020-01-01T00:00:00.000Z");
  const normalizeMtimes = (directory) => {
    for (const entry of fs.readdirSync(directory, { withFileTypes: true })) {
      const item = path.join(directory, entry.name);
      if (entry.isDirectory()) normalizeMtimes(item);
      else fs.utimesSync(item, fixedMtime, fixedMtime);
    }
    fs.utimesSync(directory, fixedMtime, fixedMtime);
  };
  normalizeMtimes(payloadDir);

  const candidates = process.platform === "win32"
    ? ["7z.exe", "7zz.exe", "7za.exe", "7z", "7zz", "7za"]
    : ["7zz", "7z", "7za"];
  const archiver = candidates.find((candidate) => {
    const result = spawnSync(candidate, ["--help"], {
      encoding: "utf8",
      windowsHide: true,
    });
    return !result.error && (result.status === 0 || result.status === 1);
  });
  assert.ok(archiver, "portable Linux staging E2E requires 7zz, 7z, or 7za");
  const archivePath = path.join(root, "libmpv_linux_x64.7z");
  const archived = spawnSync(
    archiver,
    ["a", "-t7z", "-mx=9", archivePath, ...Object.keys(payload)],
    { cwd: payloadDir, encoding: "utf8", windowsHide: true, timeout: 60_000 },
  );
  assert.equal(archived.status, 0, archived.stderr || archived.stdout || "fixture 7z archive creation failed");
  const archiveBytes = fs.readFileSync(archivePath);
  const archiveSha256 = sha256(archiveBytes);
  const reportUrl = "https://github.com/BurntToasters/ffmpeg_osx-builder/releases/download/libmpv-9.0.2/libmpv-report.json";
  const targetIds = [
    "macos-arm64",
    "macos-x64",
    "linux-arm64",
    "linux-x64",
    "win-arm64",
    "win-x64",
  ];
  const targets = Object.fromEntries(targetIds.map((target) => {
    const [osName, architecture] = target.split("-");
    const archiveName = `libmpv_${osName === "macos" ? "macOS" : osName}_${architecture}.7z`;
    return [target, {
      target,
      status: "success",
      duration_ms: 1,
      smoke: "passed",
      archive: `dist/${archiveName}`,
      expected_archive: `dist/${archiveName}`,
      sha256: archiveSha256,
    }];
  }));
  const reportBytes = Buffer.from(`${JSON.stringify({
    commit: "a".repeat(40),
    version: "9.0.2",
    started_at: "2026-01-01T00:00:00.000Z",
    finished_at: "2026-01-01T00:00:01.000Z",
    success: true,
    targets,
  }, null, 2)}\n`);
  const rootDir = path.join(root, "real-resolver-root");
  fs.mkdirSync(path.dirname(checksumsPath(rootDir)), { recursive: true });
  fs.writeFileSync(checksumsPath(rootDir), `${JSON.stringify(buildChecksumsManifest({
    pin: { version: "9.0.2", release_tag: "libmpv-9.0.2", report_sha256: sha256(reportBytes) },
    commit: "a".repeat(40),
    targets: {
      "linux-x64": {
        archiveSha256,
        files: Object.fromEntries(Object.entries(payload).map(([name, contents]) => [name, sha256(contents)])),
      },
    },
  }), null, 2)}\n`);
  fs.writeFileSync(path.join(rootDir, ".libmpv"), `${JSON.stringify({
    version: "9.0.2",
    release_tag: "libmpv-9.0.2",
    report_url: reportUrl,
    report_sha256: sha256(reportBytes),
  }, null, 2)}\n`);
  const fetchImpl = async (url) => {
    const bytes = String(url) === reportUrl ? reportBytes : archiveBytes;
    return {
      status: 200,
      ok: true,
      url: String(url),
      headers: { get: () => String(bytes.length) },
      arrayBuffer: async () => Uint8Array.from(bytes).buffer,
    };
  };
  const resolved = await resolveLibmpvFiles("linux-x64", {
    rootDir,
    fetchImpl,
  });
  return { resolved, archiveSha256, archiver };
}

test("treats glibc, GTK, and GPU driver libs as system", () => {
  assert.equal(isSystemLib("libc.so.6"), true);
  assert.equal(isSystemLib("libstdc++.so.6"), true);
  assert.equal(isSystemLib("libgtk-3.so.0"), true);
  assert.equal(isSystemLib("libGL.so.1"), true);
  assert.equal(isSystemLib("libnvidia-glcore.so.1"), true);
  assert.equal(isSystemLib("ld-linux-x86-64.so.2"), true);
});

test("treats desktop text/crypto/mount libs as system (runtime provides them)", () => {
  assert.equal(isSystemLib("libfontconfig.so.1"), true);
  assert.equal(isSystemLib("libfreetype.so.6"), true);
  assert.equal(isSystemLib("libharfbuzz.so.0"), true);
  assert.equal(isSystemLib("libharfbuzz-subset.so.0"), true);
  assert.equal(isSystemLib("libpcre2-8.so.0"), true);
  assert.equal(isSystemLib("libffi.so.8"), true);
  assert.equal(isSystemLib("libmount.so.1"), true);
  assert.equal(isSystemLib("libblkid.so.1"), true);
  assert.equal(isSystemLib("libssl.so.3"), true);
  assert.equal(isSystemLib("libcrypto.so.3"), true);
  assert.equal(isSystemLib("libcurl.so.4"), true);
  assert.equal(isSystemLib("libexpat.so.1"), true);
  assert.equal(isSystemLib("libz.so.1"), true);
  assert.equal(isSystemLib("libdbus-1.so.3"), true);
});

test("does not treat libmpv or FFmpeg as system", () => {
  assert.equal(isSystemLib("libmpv.so.2"), false);
  assert.equal(isSystemLib("libavcodec.so.61"), false);
  assert.equal(isSystemLib("libayatana-appindicator3.so.1"), false);
  assert.equal(isSystemLib("libass.so.9"), false);
});

test("parseLddOutput maps sonames, skips vdso, flags not-found", () => {
  const deps = parseLddOutput(`
	linux-vdso.so.1 (0x00007ffe)
	libmpv.so.2 => /lib/x86_64-linux-gnu/libmpv.so.2 (0x0001)
	libavcodec.so.61 => /lib/x86_64-linux-gnu/libavcodec.so.61 (0x0002)
	libmissing.so.1 => not found
	libc.so.6 => /lib/x86_64-linux-gnu/libc.so.6 (0x0003)
	/lib64/ld-linux-x86-64.so.2 (0x0004)
`);
  assert.deepEqual(
    deps.map((d) => d.soname),
    [
      "libmpv.so.2",
      "libavcodec.so.61",
      "libmissing.so.1",
      "libc.so.6",
      "ld-linux-x86-64.so.2",
    ],
  );
  assert.equal(
    deps.find((d) => d.soname === "libmpv.so.2").resolved,
    "/lib/x86_64-linux-gnu/libmpv.so.2",
  );
  assert.equal(deps.find((d) => d.soname === "libmissing.so.1").resolved, null);
});

test("collectCopyPlan walks ldd, skips system and already-bundled names", () => {
  const lddMap = {
    "/bundle/dacx": `
	libflutter_linux_gtk.so => /bundle/lib/libflutter_linux_gtk.so (0x1)
	libmpv.so.2 => /usr/lib/libmpv.so.2 (0x2)
	libc.so.6 => /lib/libc.so.6 (0x3)
`,
    "/usr/lib/libmpv.so.2": `
	libavcodec.so.61 => /usr/lib/libavcodec.so.61 (0x1)
	libc.so.6 => /lib/libc.so.6 (0x2)
`,
    "/usr/lib/libavcodec.so.61": `
	libc.so.6 => /lib/libc.so.6 (0x1)
`,
  };
  const plan = collectCopyPlan({
    seeds: ["/bundle/dacx"],
    existingNames: ["libflutter_linux_gtk.so"],
    ldd: (file) => lddMap[file] || "",
  });
  assert.deepEqual(
    plan.toCopy.map((e) => e.soname).sort(),
    ["libavcodec.so.61", "libmpv.so.2"],
  );
  assert.deepEqual(plan.missing, []);
});

test("collectCopyPlan records unresolved non-system deps", () => {
  const plan = collectCopyPlan({
    seeds: ["/plugin.so"],
    existingNames: [],
    ldd: () => "\tlibmpv.so.2 => not found\n",
  });
  assert.deepEqual(plan.toCopy, []);
  assert.deepEqual(plan.missing, ["libmpv.so.2"]);
});

test("assertLibmpvVendored accepts a copy plan or an already-bundled SONAME", () => {
  assert.doesNotThrow(() =>
    assertLibmpvVendored({
      existingNames: [],
      toCopy: [{ soname: "libmpv.so.2", source: "/usr/lib/libmpv.so.2" }],
    }),
  );
  assert.doesNotThrow(() =>
    assertLibmpvVendored({
      existingNames: ["libmpv.so.2"],
      toCopy: [],
    }),
  );
  assert.throws(
    () => assertLibmpvVendored({ existingNames: ["libfoo.so"], toCopy: [] }),
    /libmpv\.so\.2/,
  );
});

test("treats font, text-stack, and container libs as system", () => {
  for (const name of [
    "libfontconfig.so.1",
    "libfreetype.so.6",
    "libharfbuzz.so.0",
    "libharfbuzz-subset.so.0",
    "libfribidi.so.0",
    "libgraphite2.so.3",
    "libthai.so.0",
    "libdatrie.so.1",
    "libpcre2-8.so.0",
    "libffi.so.8",
    "libexpat.so.1",
    "libpng16.so.16",
    "libpixman-1.so.0",
    "libbrotlidec.so.1",
    "libbrotlicommon.so.1",
  ]) {
    assert.equal(isSystemLib(name), true, name);
  }
});

test("treats mount, TLS, compression, and IPC libs as system", () => {
  for (const name of [
    "libmount.so.1",
    "libblkid.so.1",
    "libuuid.so.1",
    "libselinux.so.1",
    "libssl.so.3",
    "libcrypto.so.3",
    "liblzma.so.5",
    "libzstd.so.1",
    "libz.so.1",
    "libdbus-1.so.3",
    "libICE.so.6",
    "libSM.so.6",
    "libxkbfile.so.1",
    "libudev.so.1",
    "libsystemd.so.0",
    "libcap.so.2",
    "libgcrypt.so.20",
    "libgpg-error.so.0",
    "liblz4.so.1",
    "libcurl.so.4",
    "libnghttp2.so.14",
    "libpsl.so.5",
    "libxml2.so.2",
    "libsqlite3.so.0",
    "libxcb-render.so.0",
    "libxcb-shm.so.0",
    "libxcb-shape.so.0",
    "libxcb-xkb.so.1",
    "libxcb-icccm.so.4",
    "libxcb-image.so.0",
    "libxcb-keysyms.so.1",
    "libxcb-util.so.1",
    "libxcb-cursor.so.0",
  ]) {
    assert.equal(isSystemLib(name), true, name);
  }
});

test("keeps media and helper libs vendored", () => {
  for (const name of [
    "libmpv.so.2",
    "libavcodec.so.61",
    "libavformat.so.61",
    "libavutil.so.59",
    "libswscale.so.8",
    "libswresample.so.5",
    "libass.so.9",
    "libplacebo.so.349",
    "libluajit-5.1.so.2",
    "libuchardet.so.0",
    "librubberband.so.2",
    "libarchive.so.13",
    "libvulkan.so.1",
    "libva.so.2",
  ]) {
    assert.equal(isSystemLib(name), false, name);
  }
});

test("ensureBinaryRpath adds $ORIGIN/lib to the launcher binary", () => {
  const calls = [];
  const patchelf = (args) => {
    calls.push(args);
    if (args[0] === "--print-rpath") {
      return { status: 0, stdout: "", stderr: "" };
    }
    return { status: 0, stdout: "", stderr: "" };
  };
  const next = ensureBinaryRpath("/bundle/dacx", { patchelf });
  assert.equal(next, "$ORIGIN/lib");
  assert.deepEqual(calls[1], ["--set-rpath", "$ORIGIN/lib", "/bundle/dacx"]);
});

test("ensureBinaryRpath keeps an existing binary rpath", () => {
  const calls = [];
  const patchelf = (args) => {
    calls.push(args);
    if (args[0] === "--print-rpath") {
      return { status: 0, stdout: "$ORIGIN/lib", stderr: "" };
    }
    return { status: 0, stdout: "", stderr: "" };
  };
  assert.equal(
    ensureBinaryRpath("/bundle/dacx", { patchelf }),
    "$ORIGIN/lib",
  );
  assert.equal(calls.length, 1);
});

test("collectCopyPlan skips desktop-stack libs from the media closure", () => {
  const plan = collectCopyPlan({
    seeds: ["/bundle/dacx"],
    existingNames: [],
    ldd: () => `
\tlibmpv.so.2 => /usr/lib/libmpv.so.2 (0x1)
\tlibfontconfig.so.1 => /usr/lib/libfontconfig.so.1 (0x2)
\tlibfreetype.so.6 => /usr/lib/libfreetype.so.6 (0x3)
\tlibssl.so.3 => /usr/lib/libssl.so.3 (0x4)
\tlibc.so.6 => /lib/libc.so.6 (0x5)
`,
  });
  assert.deepEqual(
    plan.toCopy.map((e) => e.soname),
    ["libmpv.so.2"],
  );
});

test("ensureBinaryLibRpath adds $ORIGIN/lib without dropping existing entries", () => {
  let current = "/app/lib";
  const calls = [];
  const fake = (args) => {
    calls.push(args);
    if (args[0] === "--print-rpath") {
      return { status: 0, stdout: `${current}\n`, stderr: "" };
    }
    current = args[1];
    return { status: 0, stdout: "", stderr: "" };
  };
  const next = ensureBinaryLibRpath("/bundle/dacx", { patchelf: fake });
  assert.equal(next, "/app/lib:$ORIGIN/lib");
  const again = ensureBinaryLibRpath("/bundle/dacx", { patchelf: fake });
  assert.equal(again, "/app/lib:$ORIGIN/lib");
  assert.equal(calls.filter((c) => c[0] === "--set-rpath").length, 1);
});

test("portable Linux staging resolves a real 7z fixture and writes repeatable evidence", async (t) => {
  const evidenceDir = path.join(
    repoRoot,
    "test-results",
    "e2e",
    "linux-portable-libmpv",
  );
  const tempRoot = fs.mkdtempSync(path.join(os.tmpdir(), "dacx-linux-portable-"));
  t.after(() => fs.rmSync(tempRoot, { recursive: true, force: true }));
  const { resolved: source, archiveSha256, archiver } =
    await resolveRealLinuxLibmpvFixture(tempRoot);
  const configureStage = path.join(tempRoot, "configure-stage");
  const firstConfigureStage = await stageLinuxLibmpv(configureStage, source);
  const mpvPcPath = path.join(configureStage, "lib", "pkgconfig", "mpv.pc");
  const mpvPc = fs.readFileSync(mpvPcPath, "utf8");
  assert.match(mpvPc, /^Version: 2\.6\.0$/m);
  assert.doesNotMatch(mpvPc, /^Version: (?:0\.42\.0|9\.0\.2)$/m);
  const firstConfigureFingerprint = directoryFingerprint(configureStage);
  const repeatedConfigureStage = await stageLinuxLibmpv(configureStage, source);
  assert.equal(repeatedConfigureStage.reused, true);
  assert.equal(directoryFingerprint(configureStage), firstConfigureFingerprint);

  const invalidSource = { ...source, target: "linux-arm64" };
  assert.throws(() => stageLinuxLibmpv(configureStage, invalidSource));
  assert.equal(directoryFingerprint(configureStage), firstConfigureFingerprint,
    "a failed resolver validation must preserve the previous valid stage byte-for-byte");

  const malformedClientHeader = path.join(tempRoot, "malformed-client.h");
  fs.writeFileSync(malformedClientHeader, "#define MPV_CLIENT_API_VERSION MPV_MAKE_VERSION(2)\n");
  const malformedReceipt = JSON.parse(fs.readFileSync(source.receiptPath, "utf8"));
  malformedReceipt.files["include/mpv/client.h"] = sha256(fs.readFileSync(malformedClientHeader));
  const malformedReceiptPath = path.join(tempRoot, "malformed-source-receipt.json");
  fs.writeFileSync(malformedReceiptPath, `${JSON.stringify(malformedReceipt, null, 2)}\n`);
  const malformedHeaderSource = {
    ...source,
    headers: { ...source.headers, client: malformedClientHeader },
    receiptPath: malformedReceiptPath,
  };
  assert.throws(() => stageLinuxLibmpv(configureStage, malformedHeaderSource), /client API version/i);
  assert.equal(directoryFingerprint(configureStage), firstConfigureFingerprint,
    "an invalid verified client API header must not replace the previous valid stage");

  const unrelatedDestination = path.join(tempRoot, "unrelated-existing-directory");
  fs.mkdirSync(unrelatedDestination);
  const unrelatedSentinel = path.join(unrelatedDestination, "keep.txt");
  fs.writeFileSync(unrelatedSentinel, "unrelated user data\n");
  assert.throws(() => stageLinuxLibmpv(unrelatedDestination, source));
  assert.equal(fs.readFileSync(unrelatedSentinel, "utf8"), "unrelated user data\n");
  assert.throws(() => stageLinuxLibmpv(unrelatedDestination, invalidSource));
  assert.equal(fs.readFileSync(unrelatedSentinel, "utf8"), "unrelated user data\n",
    "pin validation failure must not alter an arbitrary destination");
  assert.deepEqual(
    fs.readdirSync(tempRoot).filter((name) => name.startsWith(".configure-stage.stage-")),
    [],
    "failed stages must clean up their temporary sibling",
  );

  if (process.platform !== "win32") {
    const symlinkTarget = path.join(tempRoot, "symlink-target");
    const symlinkDestination = path.join(tempRoot, "symlink-stage");
    fs.mkdirSync(symlinkTarget);
    const symlinkSentinel = path.join(symlinkTarget, "keep.txt");
    fs.writeFileSync(symlinkSentinel, "symlink target data\n");
    fs.symlinkSync(symlinkTarget, symlinkDestination, "dir");
    assert.throws(() => stageLinuxLibmpv(symlinkDestination, source));
    assert.equal(fs.readFileSync(symlinkSentinel, "utf8"), "symlink target data\n");
  }

  const bundleDir = path.join(tempRoot, "bundle");
  const libDir = path.join(bundleDir, "lib");
  const binary = path.join(bundleDir, "dacx");
  const hostLibDir = path.join(tempRoot, "host-libs");
  fs.mkdirSync(libDir, { recursive: true });
  fs.mkdirSync(hostLibDir, { recursive: true });
  await stageResolvedLinuxLibmpv(bundleDir, source);
  fs.writeFileSync(binary, "fixture runner executable\n");
  const hostAvcodec = path.join(hostLibDir, "libavcodec.so.61");
  fs.writeFileSync(hostAvcodec, "fixture playback dependency\n");
  const resolverTargets = [];
  const rpaths = new Map();
  const patchelfSetTargets = [];
  const patchelf = (args) => {
    if (args[0] === "--print-rpath") {
      return { status: 0, stdout: rpaths.get(args[1]) || "", stderr: "" };
    }
    if (args[0] === "--set-rpath") {
      rpaths.set(args[2], args[1]);
      patchelfSetTargets.push(args[2]);
      fs.appendFileSync(args[2], `\npatchelf-mutation:${args[1]}\n`);
      return { status: 0, stdout: "", stderr: "" };
    }
    return { status: 1, stdout: "", stderr: `unexpected patchelf args: ${args.join(" ")}` };
  };
  const ldd = (file) => {
    if (file === binary) {
      return `\tlibmpv.so.2 => /host/lib/libmpv.so.2 (0x1)\n` +
        `\tlibavcodec.so.61 => ${hostAvcodec} (0x2)\n` +
        `\tlibgtk-3.so.0 => /runtime/libgtk-3.so.0 (0x2)\n` +
        `\tlibssl.so.3 => /runtime/libssl.so.3 (0x3)\n`;
    }
    if (file === path.join(libDir, "libmpv.so.2")) {
      return `\tlibssl.so.3 => /runtime/libssl.so.3 (0x1)\n` +
        `\tlibcrypto.so.3 => /runtime/libcrypto.so.3 (0x2)\n` +
        `\tlibc.so.6 => /lib/libc.so.6 (0x3)\n`;
    }
    return "\tlibc.so.6 => /lib/libc.so.6 (0x1)\n";
  };

  const staged = await vendorLinuxNativeLibs(bundleDir, {
    resolveLibmpvFiles: async (target) => {
      resolverTargets.push(target);
      return source;
    },
    ldd,
    patchelf,
    log: () => {},
  });
  const firstBundleLibraryHash = sha256(fs.readFileSync(path.join(libDir, "libmpv.so.2")));
  const repeatedStaged = await vendorLinuxNativeLibs(bundleDir, {
    resolveLibmpvFiles: async (target) => {
      resolverTargets.push(target);
      return source;
    },
    ldd,
    patchelf,
    log: () => {},
  });

  assert.deepEqual(resolverTargets, ["linux-x64", "linux-x64"]);
  const bundledLibrary = path.join(libDir, "libmpv.so.2");
  assert.deepEqual(fs.readFileSync(bundledLibrary), fs.readFileSync(source.libraryPath));
  assert.equal(firstBundleLibraryHash, sha256(fs.readFileSync(source.libraryPath)));
  assert.deepEqual(repeatedStaged.copied, [],
    "the second pass should reuse the previously vendored dependency");
  assert.equal(patchelfSetTargets.includes(bundledLibrary), false,
    "patchelf must never mutate the verified provider library");
  assert.equal(rpaths.has(bundledLibrary), false,
    "all libmpv DT_NEEDED entries are runtime/system libraries, so it needs no bundle RPATH");
  assert.ok(staged.copied.includes("libavcodec.so.61"));
  assert.equal(fs.existsSync(path.join(libDir, "libssl.so.3")), false);
  assert.equal(fs.existsSync(path.join(libDir, "libcrypto.so.3")), false);
  assert.match(
    fs.readFileSync(path.join(libDir, "libavcodec.so.61"), "utf8"),
    /^fixture playback dependency\n\npatchelf-mutation:\$ORIGIN\n$/u,
  );
  assert.equal(rpaths.get(binary), "$ORIGIN/lib");
  assert.equal(rpaths.get(path.join(libDir, "libavcodec.so.61")), "$ORIGIN");

  const provenanceDir = path.join(bundleDir, "share", "doc", "dacx", "libmpv");
  const receiptPath = path.join(provenanceDir, "source-receipt.json");
  const receipt = JSON.parse(fs.readFileSync(receiptPath, "utf8"));
  assert.equal(receipt.target, "linux-x64");
  assert.equal(receipt.version, source.version);
  for (const name of [
    "source-report.json",
    "DISTRIBUTION.md",
    "COPYING.LGPLv2.1",
    "Copyright",
    "THIRD-PARTY-NOTICES.txt",
    "include/mpv/client.h",
    "include/mpv/render.h",
    "include/mpv/render_gl.h",
    "include/mpv/render_d3d11.h",
    "include/mpv/stream_cb.h",
  ]) {
    assert.equal(fs.existsSync(path.join(provenanceDir, name)), true, name);
  }

  const evidence = {
    schema: "dacx.e2e.linux-portable-libmpv.v1",
    status: "passed",
    synthetic: true,
    releaseProof: false,
    packageVersion,
    fixture: {
      target: source.target,
      libmpvVersion: source.version,
      commit: source.commit,
      reportSha256: source.reportSha256,
      archiveSha256,
      archiveTool: archiver,
      archiveFormat: "7z",
    },
    checks: {
      resolverTarget: resolverTargets[0],
      actualBuilderMpvVersion: "mpv v0.42.0",
      pkgConfigMpvVersion: /Version: 2\.6\.0/m.test(mpvPc) ? "2.6.0" : null,
      configureStageRepeatReused: repeatedConfigureStage.reused,
      failedResolverPreservedStage: directoryFingerprint(configureStage) === firstConfigureFingerprint,
      unrelatedDestinationPreserved: fs.readFileSync(unrelatedSentinel, "utf8") === "unrelated user data\n",
      tempSiblingCleaned: fs.readdirSync(tempRoot).every((name) => !name.startsWith(".configure-stage.stage-")),
      verifiedLibraryStaged: sha256(fs.readFileSync(bundledLibrary)),
      pinnedLibraryUnmodifiedAfterTwoPasses: firstBundleLibraryHash === sha256(fs.readFileSync(source.libraryPath)),
      secondBundlePassSucceeded: repeatedStaged.target === "linux-x64",
      patchelfMutatedConsumer: patchelfSetTargets.includes(binary) &&
        patchelfSetTargets.includes(path.join(libDir, "libavcodec.so.61")),
      dependencyClosure: staged.copied,
      systemGtkPreserved: !fs.existsSync(path.join(libDir, "libgtk-3.so.0")),
      systemOpenSslPreserved: !fs.existsSync(path.join(libDir, "libssl.so.3")) &&
        !fs.existsSync(path.join(libDir, "libcrypto.so.3")),
      binaryRpath: rpaths.get(binary),
      libraryRpath: rpaths.get(bundledLibrary),
      sourceReceipt: "bundle/share/doc/dacx/libmpv/source-receipt.json",
      sourceReceiptSha256: sha256(fs.readFileSync(receiptPath)),
      legalFilesAndHeadersRetained: true,
    },
  };
  fs.rmSync(evidenceDir, { recursive: true, force: true });
  fs.mkdirSync(evidenceDir, { recursive: true });
  const evidencePath = path.join(evidenceDir, "portable-linux-libmpv.json");
  fs.writeFileSync(evidencePath, `${JSON.stringify(evidence, null, 2)}\n`);
  assert.equal(JSON.parse(fs.readFileSync(evidencePath, "utf8")).status, "passed");
});
