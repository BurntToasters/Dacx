import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { after, test } from "node:test";
import { fileURLToPath } from "node:url";
import { buildChecksumsManifest, checksumsPath, resolveLibmpvFiles, sevenZipExecutable } from "./get-libmpv.js";
import { WINDOWS_RUNTIME_FILES, stageResolvedWindowsLibmpv } from "./stage-windows-libmpv.js";
import {
  checkWindowsLibmpvRuntime,
  checkWindowsLibmpvStage,
  runWindowsMsiAfterLibmpvCheck,
} from "./check-native-libs.js";

const repoRoot = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const evidenceRoot = path.join(repoRoot, "test-results", "e2e", "windows-libmpv");
const checks = [];
const targetIds = ["macos-arm64", "macos-x64", "linux-arm64", "linux-x64", "win-arm64", "win-x64"];
const commit = "f".repeat(40);
const winTarget = "win-x64";

function sha256(value) {
  return crypto.createHash("sha256").update(value).digest("hex");
}

function payloadFiles() {
  return {
    "libmpv-2.dll": Buffer.from("fixture pinned libmpv-2.dll win-x64"),
    "libmpv.dll.a": Buffer.from("!<arch>\n"),
    "include/mpv/client.h": Buffer.from("/* fixture client.h win-x64 */\n"),
    "include/mpv/render.h": Buffer.from("/* fixture render.h win-x64 */\n"),
    "include/mpv/render_gl.h": Buffer.from("/* fixture render_gl.h win-x64 */\n"),
    "include/mpv/render_d3d11.h": Buffer.from("/* fixture render_d3d11.h win-x64 */\n"),
    "include/mpv/stream_cb.h": Buffer.from("/* fixture stream_cb.h win-x64 */\n"),
    "DISTRIBUTION.md": Buffer.from("fixture distribution notice\n"),
    "COPYING.LGPLv2.1": Buffer.from("fixture LGPL notice\n"),
    Copyright: Buffer.from("fixture copyright notice\n"),
    "THIRD-PARTY-NOTICES.txt": Buffer.from("fixture third-party notices\n"),
  };
}

function builderPackageInputs() {
  const builderRoot = path.resolve(repoRoot, "..", "ffmpeg_osx-builder");
  const publicationPath = path.join(builderRoot, "scripts", "lib", "publication.js");
  if (!fs.existsSync(publicationPath)) {
    return Object.keys(payloadFiles());
  }
  const result = spawnSync(process.execPath, [
    "-e",
    "const { packageInputs } = require(process.env.DACX_BUILDER_PUBLICATION); process.stdout.write(JSON.stringify(packageInputs('win')));",
  ], {
    cwd: builderRoot,
    encoding: "utf8",
    env: { ...process.env, DBUILD_PRODUCT: "libmpv", DACX_BUILDER_PUBLICATION: publicationPath },
  });
  assert.equal(result.status, 0, result.stderr || "builder packageInputs() fixture failed");
  return [...JSON.parse(result.stdout), "DISTRIBUTION.md", "COPYING.LGPLv2.1", "Copyright"];
}

function createActualSevenZip(payload, workspace) {
  const executable = sevenZipExecutable();

  const payloadDir = path.join(workspace, "payload");
  fs.mkdirSync(payloadDir, { recursive: true });
  const inputNames = builderPackageInputs();
  assert.deepEqual([...Object.keys(payload).sort()], [...inputNames].sort(),
    "fixture archive paths must match scripts/cli.js packageInputs plus its legal files");
  for (const [relative, contents] of Object.entries(payload)) {
    const filePath = path.join(payloadDir, ...relative.split("/"));
    fs.mkdirSync(path.dirname(filePath), { recursive: true });
    fs.writeFileSync(filePath, contents);
  }
  const archivePath = path.join(workspace, "libmpv_win_x64.7z");
  const result = spawnSync(executable, ["a", "-t7z", "-mx=9", archivePath,
    ...inputNames.map((relative) => relative.split("/").join(path.sep))], {
    cwd: payloadDir,
    encoding: "utf8",
    windowsHide: true,
    timeout: 60_000,
  });
  assert.equal(result.status, 0, result.stderr || result.stdout || "7z fixture creation failed");
  return fs.readFileSync(archivePath);
}

function targetArchive(target) {
  const [osName, arch] = target.split("-");
  return `libmpv_${osName === "macos" ? "macOS" : osName}_${arch}.7z`;
}

function reportFor(archiveBytes) {
  const targets = Object.fromEntries(targetIds.map((target) => {
    const archive = target === winTarget ? archiveBytes : Buffer.from(`fixture-${target}`);
    const expectedArchive = `dist/${targetArchive(target)}`;
    return [target, {
      target,
      status: "success",
      duration_ms: 1,
      smoke: "passed",
      archive: expectedArchive,
      expected_archive: expectedArchive,
      sha256: sha256(archive),
    }];
  }));
  return {
    commit,
    version: "9.0.2",
    started_at: "2026-01-01T00:00:00.000Z",
    finished_at: "2026-01-01T00:00:01.000Z",
    success: true,
    targets,
  };
}

function fetchResponse(bytes) {
  return {
    ok: true,
    status: 200,
    url: "https://github.com/BurntToasters/ffmpeg_osx-builder/releases/download/libmpv-9.0.2/fixture",
    headers: { get: () => String(bytes.length) },
    arrayBuffer: async () => Uint8Array.from(bytes).buffer,
  };
}

async function createResolvedFixture(workspace) {
  const payload = payloadFiles();
  const archiveBytes = createActualSevenZip(payload, workspace);
  const reportBytes = Buffer.from(JSON.stringify(reportFor(archiveBytes)));
  const rootDir = path.join(workspace, "fixture-repo");
  fs.mkdirSync(path.dirname(checksumsPath(rootDir)), { recursive: true });
  const reportUrl = "https://github.com/BurntToasters/ffmpeg_osx-builder/releases/download/libmpv-9.0.2/libmpv-report.json";
  fs.writeFileSync(path.join(rootDir, ".libmpv"), `${JSON.stringify({
    version: "9.0.2",
    release_tag: "libmpv-9.0.2",
    report_url: reportUrl,
    report_sha256: sha256(reportBytes),
  }, null, 2)}\n`);
  fs.writeFileSync(checksumsPath(rootDir), `${JSON.stringify(buildChecksumsManifest({
    pin: { version: "9.0.2", release_tag: "libmpv-9.0.2", report_sha256: sha256(reportBytes) },
    commit,
    targets: {
      [winTarget]: {
        archiveSha256: sha256(archiveBytes),
        files: Object.fromEntries(Object.entries(payload).map(([name, bytes]) => [name, sha256(bytes)])),
      },
    },
  }), null, 2)}\n`);
  const fetchImpl = async (url) => {
    if (String(url) === reportUrl) return fetchResponse(reportBytes);
    if (String(url).endsWith("/libmpv_win_x64.7z")) return fetchResponse(archiveBytes);
    throw new Error(`unexpected fixture URL ${url}`);
  };
  const resolved = await resolveLibmpvFiles(winTarget, { rootDir, fetchImpl });
  return { resolved, payload, archiveBytes, reportBytes, rootDir };
}

function createStageCommandStub(workspace, expectedScript, callLog) {
  const required = [
    "libmpv-2.dll",
    "libmpv.dll.a",
    "include/client.h",
    "include/render.h",
    "include/render_gl.h",
    "include/render_d3d11.h",
    "include/stream_cb.h",
  ];
  if (process.platform === "win32") {
    const stub = path.join(workspace, "fixture-node.cmd");
    const script = [
      "@echo off",
      "setlocal",
      // CMake passes the stager with forward slashes.
      "set \"DACX_STAGE_SCRIPT=%~1\"",
      "set \"DACX_STAGE_SCRIPT=%DACX_STAGE_SCRIPT:/=\\%\"",
      `if /I not "%DACX_STAGE_SCRIPT%"=="${expectedScript}" exit /b 41`,
      "if not \"%~2\"==\"--destination\" exit /b 42",
      ...required.map((name) => `if not exist "%~3\\${name.replaceAll("/", "\\")}" exit /b 43`),
      "echo %~3>>\"%DACX_WINDOWS_STAGE_LOG%\"",
      "exit /b 0",
      "",
    ].join("\r\n");
    fs.writeFileSync(stub, script);
    return stub;
  }

  const stub = path.join(workspace, "fixture-node.sh");
  const requiredChecks = required.map((name) => `test -f \"$3/${name}\" || exit 43`).join("\n");
  fs.writeFileSync(stub, [
    "#!/bin/sh",
    `test \"$1\" = \"$DACX_EXPECTED_STAGE_SCRIPT\" || exit 41`,
    "test \"$2\" = \"--destination\" || exit 42",
    requiredChecks,
    "printf '%s\\n' \"$3\" >> \"$DACX_WINDOWS_STAGE_LOG\"",
    "exit 0",
    "",
  ].join("\n"));
  fs.chmodSync(stub, 0o755);
  return stub;
}

// CMake reads backslashes in quoted arguments as escapes.
function cmakePath(value) {
  return value.replaceAll("\\", "/");
}

async function records(name, operation) {
  try {
    const value = await operation();
    checks.push({ name, status: "passed" });
    return value;
  } catch (error) {
    checks.push({ name, status: "failed", error: error.message });
    throw error;
  }
}

test("real builder-shaped 7z stages the Windows provider, receipts, and notices without touching ANGLE", async () => {
  await records("normal Windows stage preserves ANGLE", async () => {
    fs.rmSync(evidenceRoot, { recursive: true, force: true });
    fs.mkdirSync(evidenceRoot, { recursive: true });
    const workspace = fs.mkdtempSync(path.join(os.tmpdir(), "dacx-win-libmpv-stage-"));
    try {
      const fixture = await createResolvedFixture(workspace);
      assert.deepEqual(fixture.archiveBytes.subarray(0, 6), Buffer.from([0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c]));
      const buildRoot = path.join(workspace, "build", "windows", "x64");
      const angleDir = path.join(buildRoot, "ANGLE");
      fs.mkdirSync(path.join(angleDir, "include", "EGL"), { recursive: true });
      fs.writeFileSync(path.join(angleDir, "libEGL.dll"), "existing ANGLE DLL");
      fs.writeFileSync(path.join(angleDir, "include", "EGL", "egl.h"), "existing ANGLE SDK header");
      const angleBefore = [
        fs.readFileSync(path.join(angleDir, "libEGL.dll")),
        fs.readFileSync(path.join(angleDir, "include", "EGL", "egl.h")),
      ].map(sha256);

      const stageDir = path.join(buildRoot, "libmpv");
      const staged = await stageResolvedWindowsLibmpv(stageDir, fixture.resolved);
      const stagedCheck = checkWindowsLibmpvStage(stageDir, fixture.resolved);
      assert.equal(stagedCheck.passed, true, stagedCheck.failures.join("\n"));
      assert.equal(staged.directory, stageDir);
      for (const name of ["libmpv-2.dll", "libmpv.dll.a", "include/mpv/client.h", "include/mpv/render.h",
        "include/mpv/render_gl.h", "include/mpv/render_d3d11.h", "include/mpv/stream_cb.h",
        ...WINDOWS_RUNTIME_FILES]) {
        assert.equal(fs.existsSync(path.join(stageDir, ...name.split("/"))), true, `missing ${name}`);
      }
      const stagedReceipt = JSON.parse(fs.readFileSync(path.join(stageDir, "source-receipt.json"), "utf8"));
      assert.equal(stagedReceipt.target, winTarget);
      assert.equal(stagedReceipt.archive_sha256, fixture.resolved.archiveSha256);

      const runtimeDir = path.join(buildRoot, "runner", "Release");
      fs.mkdirSync(runtimeDir, { recursive: true });
      for (const name of WINDOWS_RUNTIME_FILES) {
        fs.copyFileSync(path.join(stageDir, name), path.join(runtimeDir, name));
      }
      const runtimeCheck = checkWindowsLibmpvRuntime(runtimeDir, fixture.resolved);
      assert.equal(runtimeCheck.passed, true, runtimeCheck.failures.join("\n"));

      const angleAfter = [
        fs.readFileSync(path.join(angleDir, "libEGL.dll")),
        fs.readFileSync(path.join(angleDir, "include", "EGL", "egl.h")),
      ].map(sha256);
      assert.deepEqual(angleAfter, angleBefore);
      checks.push({ name: "real 7z hash", status: "passed", sha256: sha256(fixture.archiveBytes) });
      checks.push({ name: "source receipt retained", status: "passed", sha256: sha256(fs.readFileSync(path.join(stageDir, "source-receipt.json"))) });
    } finally {
      fs.rmSync(workspace, { recursive: true, force: true });
    }
  });
});

const cmakeProbe = spawnSync("cmake", ["--version"], { encoding: "utf8", windowsHide: true });
const cmakeSkipReason = cmakeProbe.error
  ? `cmake is not on PATH (${cmakeProbe.error.code ?? cmakeProbe.error.message}); install it (brew install cmake) to run this check`
  : false;
const cmakeCheckName = "CMake symlink consumer configure and build";
if (cmakeSkipReason) checks.push({ name: cmakeCheckName, status: "skipped", reason: cmakeSkipReason });

test("real CMake configure/build resolves the provider through Flutter's symlink and media_kit consumer layout", { skip: cmakeSkipReason }, async () => {
  await records(cmakeCheckName, async () => {
    const workspace = fs.mkdtempSync(path.join(os.tmpdir(), "dacx-win-libmpv-cmake-"));
    try {
      const fixture = await createResolvedFixture(workspace);
      const cmakeBuildDir = path.join(fixture.rootDir, "build", "windows", "x64");
      const linkDir = path.join(workspace, "flutter", "ephemeral", ".plugin_symlinks", "media_kit_libs_windows_video");
      fs.mkdirSync(path.dirname(linkDir), { recursive: true });
      fs.symlinkSync(path.join(repoRoot, "libs", "windows", "media_kit_libs_windows_video"), linkDir,
        process.platform === "win32" ? "junction" : "dir");

      const expectedStageDir = path.join(cmakeBuildDir, "libmpv");
      fs.mkdirSync(path.join(expectedStageDir, "include"), { recursive: true });
      for (const name of ["libmpv-2.dll", "libmpv.dll.a", "include/client.h", "include/render.h", "include/render_gl.h"]) {
        const target = path.join(expectedStageDir, ...name.split("/"));
        fs.mkdirSync(path.dirname(target), { recursive: true });
        fs.writeFileSync(target, `stale legacy ${name}\n`);
      }
      fs.writeFileSync(path.join(expectedStageDir, "stale-legacy-file"), "stale tree sentinel");
      const stage = await stageResolvedWindowsLibmpv(expectedStageDir, fixture.resolved, { rootDir: fixture.rootDir });
      assert.equal(stage.directory, expectedStageDir);
      assert.equal(fs.readFileSync(path.join(expectedStageDir, "stale-legacy-file"), "utf8"), "stale tree sentinel");
      for (const header of ["client.h", "render.h", "render_gl.h", "render_d3d11.h", "stream_cb.h"]) {
        assert.equal(fs.existsSync(path.join(expectedStageDir, "include", header)), true,
          `media_kit_video expects flat include/${header}`);
      }

      const angleDir = path.join(cmakeBuildDir, "ANGLE");
      fs.mkdirSync(path.join(angleDir, "include"), { recursive: true });
      fs.mkdirSync(path.join(angleDir, "lib"), { recursive: true });
      for (const name of ["d3dcompiler_47.dll", "libEGL.dll", "libGLESv2.dll", "vk_swiftshader.dll", "vulkan-1.dll", "zlib.dll"]) {
        fs.writeFileSync(path.join(angleDir, name), `fixture ANGLE ${name}`);
      }
      for (const name of ["libEGL.dll.lib", "libGLESv2.dll.lib"]) {
        fs.writeFileSync(path.join(angleDir, "lib", name), `fixture ANGLE import ${name}`);
      }

      const fakeFlutterDir = path.join(workspace, "flutter-stubs");
      fs.mkdirSync(path.join(fakeFlutterDir, "flutter"), { recursive: true });
      fs.writeFileSync(path.join(fakeFlutterDir, "flutter_plugin_registrar.h"),
        "typedef void* FlutterDesktopPluginRegistrarRef;\n");
      fs.writeFileSync(path.join(fakeFlutterDir, "flutter", "plugin_registrar_windows.h"),
        '#include "../flutter_plugin_registrar.h"\n');
      const consumerPath = path.join(workspace, "consumer.cc");
      fs.writeFileSync(consumerPath, "#include <client.h>\n#include <render.h>\n#include <render_gl.h>\nint main() { return 0; }\n");
      const dependencyRecord = path.join(workspace, "video-target-dependencies.txt");
      const harness = path.join(workspace, "CMakeLists.txt");
      fs.writeFileSync(harness, [
        "cmake_minimum_required(VERSION 3.14)",
        "project(DacxWindowsLibmpvConsumerProbe LANGUAGES CXX)",
        "if(POLICY CMP0175)",
        "  cmake_policy(SET CMP0175 NEW)",
        "endif()",
        "set(FLUTTER_TARGET_PLATFORM windows-x64)",
        "set(MEDIA_KIT_LIBS_AVAILABLE ON)",
        "function(apply_standard_settings target)",
        "  target_compile_features(${target} PUBLIC cxx_std_17)",
        "endfunction()",
        "add_library(flutter INTERFACE)",
        "add_library(flutter_wrapper_plugin INTERFACE)",
        `target_include_directories(flutter INTERFACE \"${cmakePath(fakeFlutterDir)}\")`,
        `target_include_directories(flutter_wrapper_plugin INTERFACE \"${cmakePath(fakeFlutterDir)}\")`,
        `add_subdirectory(\"${cmakePath(linkDir)}/windows\" provider)`,
        "add_custom_target(media_kit_video_plugin)",
        `include(\"${cmakePath(path.join(repoRoot, "windows", "cmake", "dacx-windows-plugin-dependencies.cmake"))}\")`,
        "get_target_property(_media_kit_video_deps media_kit_video_plugin MANUALLY_ADDED_DEPENDENCIES)",
        "foreach(_required media_kit_libs_windows_video_LIBMPV_VERIFY media_kit_libs_windows_video_ANGLE_EXTRACT)",
        "  if(NOT _required IN_LIST _media_kit_video_deps)",
        "    message(FATAL_ERROR \"media_kit_video_plugin is missing build dependency ${_required}: ${_media_kit_video_deps}\")",
        "  endif()",
        "endforeach()",
        `file(WRITE \"${cmakePath(dependencyRecord)}\" \"\${_media_kit_video_deps}\")`,
        "add_executable(media_kit_video_consumer_probe",
        `  \"${cmakePath(consumerPath)}\")`,
        "target_include_directories(media_kit_video_consumer_probe PRIVATE \"${CMAKE_BINARY_DIR}/libmpv/include\")",
        // The fixture import library is not a real archive, so the probe checks its path instead of linking it.
        "if(NOT EXISTS \"${CMAKE_BINARY_DIR}/libmpv/libmpv.dll.a\")",
        "  message(FATAL_ERROR \"media_kit_video link input libmpv/libmpv.dll.a is missing\")",
        "endif()",
        "add_dependencies(media_kit_video_consumer_probe media_kit_video_plugin)",
        // Visual Studio generators otherwise write the probe to a per-config subdirectory.
        "set_target_properties(media_kit_video_consumer_probe PROPERTIES",
        "  RUNTIME_OUTPUT_DIRECTORY \"${CMAKE_BINARY_DIR}\" RUNTIME_OUTPUT_DIRECTORY_DEBUG \"${CMAKE_BINARY_DIR}\")",
        "",
      ].join("\n"));

      const stageScriptPath = path.join(repoRoot, "scripts", "stage-windows-libmpv.js");
      const callLog = path.join(workspace, "stage-calls.txt");
      const fakeNode = createStageCommandStub(workspace, stageScriptPath, callLog);
      // Like Flutter, pin the x64 platform so an ARM64 host does not default to ARM64.
      const platformArgs = process.platform === "win32" && !process.env.CMAKE_GENERATOR ? ["-A", "x64"] : [];
      const configure = spawnSync("cmake", ["-S", workspace, "-B", cmakeBuildDir, ...platformArgs,
        `-DDACX_NODE_EXECUTABLE=${fakeNode}`], {
        encoding: "utf8",
        env: { ...process.env, DACX_EXPECTED_STAGE_SCRIPT: stageScriptPath, DACX_WINDOWS_STAGE_LOG: callLog },
        timeout: 120_000,
      });
      assert.equal(configure.status, 0, configure.error?.message || configure.stderr || configure.stdout || "CMake configure failed");
      const build = spawnSync("cmake", ["--build", cmakeBuildDir, "--target", "media_kit_video_consumer_probe"], {
        encoding: "utf8",
        env: { ...process.env, DACX_EXPECTED_STAGE_SCRIPT: stageScriptPath, DACX_WINDOWS_STAGE_LOG: callLog },
        timeout: 120_000,
      });
      assert.equal(build.status, 0, build.error?.message || build.stderr || build.stdout || "CMake consumer build failed");
      const consumerBinary = path.join(cmakeBuildDir,
        `media_kit_video_consumer_probe${process.platform === "win32" ? ".exe" : ""}`);
      assert.equal(fs.existsSync(consumerBinary), true, "CMake must emit the media_kit_video consumer probe");
      const recordedDependencies = fs.readFileSync(dependencyRecord, "utf8");
      assert.match(recordedDependencies, /media_kit_libs_windows_video_LIBMPV_VERIFY/);
      assert.match(recordedDependencies, /media_kit_libs_windows_video_ANGLE_EXTRACT/);
      const stageCalls = fs.readFileSync(callLog, "utf8").trim().split(/\r?\n/);
      assert.equal(stageCalls.length, 2, "configure and the consumer build must each validate the staged provider");
      const comparablePath = (value) => process.platform === "win32" ? path.resolve(value).toLowerCase() : path.resolve(value);
      assert.ok(stageCalls.every((directory) => comparablePath(directory) === comparablePath(expectedStageDir)),
        `stage calls ${JSON.stringify(stageCalls)} must target ${expectedStageDir}`);
      checks.push({
        name: "CMake configure/build used ephemeral plugin symlink and media_kit consumer paths",
        status: "passed",
        stage_calls: stageCalls.length,
        consumer_sha256: sha256(fs.readFileSync(consumerBinary)),
      });
    } finally {
      fs.rmSync(workspace, { recursive: true, force: true });
    }
  });
});

test("stage publication preserves owned extras, rejects unrelated directories, and migrates only the recognized legacy SDK", async () => {
  await records("safe Windows libmpv stage publication", async () => {
    const workspace = fs.mkdtempSync(path.join(os.tmpdir(), "dacx-win-libmpv-publication-"));
    try {
      const fixture = await createResolvedFixture(workspace);
      const ownedDir = path.join(workspace, "owned-sdk");
      await stageResolvedWindowsLibmpv(ownedDir, fixture.resolved, { rootDir: fixture.rootDir });
      const ownedSentinel = path.join(ownedDir, "maintainer-sentinel.txt");
      fs.writeFileSync(ownedSentinel, "preserve unrelated contents in an owned SDK\n");
      const parallelResults = await Promise.all([
        stageResolvedWindowsLibmpv(ownedDir, fixture.resolved, { rootDir: fixture.rootDir }),
        stageResolvedWindowsLibmpv(ownedDir, fixture.resolved, { rootDir: fixture.rootDir }),
      ]);
      assert.equal(fs.readFileSync(ownedSentinel, "utf8"), "preserve unrelated contents in an owned SDK\n");
      assert.equal(parallelResults.length, 2);
      assert.ok(parallelResults.every((result) => result.directory === ownedDir));
      assert.equal(fs.existsSync(path.join(workspace, ".owned-sdk.dacx-stage.lock")), false);

      const unrelatedDir = path.join(workspace, "unrelated-sdk");
      fs.mkdirSync(unrelatedDir);
      fs.writeFileSync(path.join(unrelatedDir, "user-data.txt"), "must remain untouched\n");
      let unrelatedError;
      try {
        await stageResolvedWindowsLibmpv(unrelatedDir, fixture.resolved, { rootDir: fixture.rootDir });
      } catch (error) {
        unrelatedError = error;
      }
      assert.match(unrelatedError?.message ?? "", /unrelated|refusing/i);
      assert.deepEqual(fs.readdirSync(unrelatedDir), ["user-data.txt"]);
      assert.equal(fs.readFileSync(path.join(unrelatedDir, "user-data.txt"), "utf8"), "must remain untouched\n");

      const legacyDir = path.join(fixture.rootDir, "build", "windows", "x64", "libmpv");
      fs.mkdirSync(path.join(legacyDir, "include"), { recursive: true });
      for (const name of ["libmpv-2.dll", "libmpv.dll.a", "include/client.h", "include/render.h", "include/render_gl.h"]) {
        const target = path.join(legacyDir, ...name.split("/"));
        fs.mkdirSync(path.dirname(target), { recursive: true });
        fs.writeFileSync(target, `stale legacy ${name}\n`);
      }
      const legacySentinel = path.join(legacyDir, "legacy-maintainer-data.txt");
      fs.writeFileSync(legacySentinel, "preserve while migrating recognized legacy SDK\n");
      const migration = await stageResolvedWindowsLibmpv(legacyDir, fixture.resolved, { rootDir: fixture.rootDir });
      assert.equal(migration.directory, legacyDir);
      assert.equal(fs.readFileSync(legacySentinel, "utf8"), "preserve while migrating recognized legacy SDK\n");
      assert.deepEqual(fs.readFileSync(path.join(legacyDir, "libmpv-2.dll")),
        fs.readFileSync(fixture.resolved.libraryPath));
      assert.deepEqual(fs.readFileSync(path.join(legacyDir, "include", "client.h")),
        fs.readFileSync(fixture.resolved.headers.client));
      assert.equal(fs.existsSync(path.join(legacyDir, "source-receipt.json")), true);

      checks.push({
        name: "owned extras preserved, unrelated destination rejected, and legacy SDK migrated",
        status: "passed",
        concurrent_writers: parallelResults.length,
      });
    } finally {
      fs.rmSync(workspace, { recursive: true, force: true });
    }
  });
});

test("stale staged libmpv DLL blocks the MSI callback", async () => {
  await records("stale runtime DLL rejected before MSI", async () => {
    const workspace = fs.mkdtempSync(path.join(os.tmpdir(), "dacx-win-libmpv-stale-"));
    try {
      const fixture = await createResolvedFixture(workspace);
      const stageDir = path.join(workspace, "libmpv");
      await stageResolvedWindowsLibmpv(stageDir, fixture.resolved);
      const runtimeDir = path.join(workspace, "Release");
      fs.mkdirSync(runtimeDir);
      for (const name of WINDOWS_RUNTIME_FILES) {
        fs.copyFileSync(path.join(stageDir, name), path.join(runtimeDir, name));
      }
      fs.writeFileSync(path.join(runtimeDir, "libmpv-2.dll"), "stale DLL from old provider");

      let msiCreated = false;
      assert.throws(
        () => runWindowsMsiAfterLibmpvCheck(stageDir, runtimeDir, fixture.resolved, () => { msiCreated = true; }),
        /refusing MSI/i,
      );
      assert.equal(msiCreated, false);
      const result = checkWindowsLibmpvRuntime(runtimeDir, fixture.resolved);
      assert.equal(result.passed, false);
      assert.match(result.failures.join("\n"), /libmpv-2\.dll SHA-256 mismatch/i);
    } finally {
      fs.rmSync(workspace, { recursive: true, force: true });
    }
  });
});

after(() => {
  fs.mkdirSync(evidenceRoot, { recursive: true });
  const report = {
    schema: "dacx.windows.libmpv.e2e.v1",
    status: checks.length === 0 || checks.some((check) => check.status === "failed")
      ? "failed"
      : checks.some((check) => check.status === "skipped") ? "incomplete" : "passed",
    checks,
    target: winTarget,
  };
  const serialized = `${JSON.stringify(report, null, 2)}\n`;
  fs.writeFileSync(path.join(evidenceRoot, "report.json"), serialized);
  fs.writeFileSync(path.join(evidenceRoot, "report.sha256"), `${sha256(serialized)}  report.json\n`);
});
