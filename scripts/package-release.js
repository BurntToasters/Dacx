#!/usr/bin/env node

/**
 * Packages Flutter build output into distributable release artifacts.
 *
 * Usage:
 *   node scripts/package-release.js <platform>
 *
 * Platforms: win, mac, linux
 *
 * Windows produces:
 *   release/Dacx-Windows-x64.msi    (WiX Toolset installer; portable ZIP discontinued)
 *
 * macOS produces:
 *   release/Dacx-macOS.zip           (codesigned zip; from mac-codesign.sh or fallback)
 *   release/Dacx-macOS.dmg           (disk image via hdiutil)
 *
 * Linux produces:
 *   release/Dacx-Linux-x86_64.tar.gz (portable tarball; vendored libmpv)
 *   release/Dacx-Linux-x86_64.AppImage (AppImage via appimagetool; vendored libmpv)
 *   release/Dacx-Linux-x86_64.flatpak  (Flatpak bundle; vendored libmpv)
 */

import fs from "fs";
import path from "path";
import { execSync } from "child_process";
import { fileURLToPath } from "url";
import { loadLocalDotEnv } from "./xcode-env.js";
import releaseVersion from "./release-version.cjs";
import { runWindowsMsiAfterLibmpvCheck } from "./check-native-libs.js";
import { checkUnwantedNativeLibs } from "./check-unwanted-native-libs.js";
import { resolveLibmpvFiles } from "./get-libmpv.js";

const { toMsiVersion } = releaseVersion;
import {
  vendorLinuxNativeLibs,
} from "./bundle-linux-native-libs.js";

const root = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
loadLocalDotEnv();
const skipWindowsCodeSigning = process.env.SKIP_WIN_CODESIGN?.trim() === "1";

const pkg = JSON.parse(
  fs.readFileSync(path.join(root, "package.json"), "utf-8"),
);
const VERSION = pkg.version;
const AUDIO_EXTENSIONS = [
  "mp3",
  "flac",
  "wav",
  "ogg",
  "aac",
  "m4a",
  "wma",
  "opus",
  "ape",
  "alac",
  "aiff",
  "aif",
  "wv",
  "mpc",
  "m4b",
  "oga",
  "mka",
  "ac3",
  "eac3",
  "dts",
  "amr",
  "weba",
];
const VIDEO_EXTENSIONS = [
  "mp4",
  "mkv",
  "avi",
  "webm",
  "mov",
  "wmv",
  "flv",
  "m4v",
  "ts",
  "m2ts",
  "mts",
  "mpg",
  "mpeg",
  "vob",
  "ogv",
  "3gp",
  "f4v",
];
const PLAYLIST_EXTENSIONS = ["m3u", "m3u8", "pls"];
const SUPPORTED_MEDIA_EXTENSIONS = [
  ...AUDIO_EXTENSIONS,
  ...VIDEO_EXTENSIONS,
  ...PLAYLIST_EXTENSIONS,
];
const MUSIC_FILE_ICON_SOURCE_PNG = path.join(
  root,
  "assets",
  "dacx_music_icon.png",
);
const WINDOWS_MUSIC_FILE_ICON_NAME = "dacx_music_icon.ico";
const MACOS_MUSIC_FILE_ICON_NAME = "dacx_music_icon.icns";

const platform = process.argv[2];
if (!platform) {
  console.error("Usage: node scripts/package-release.js <win|mac|linux>");
  process.exit(1);
}

const releaseDir = path.join(root, "release");
fs.mkdirSync(releaseDir, { recursive: true });

const THIRD_PARTY_NOTICES = "THIRD_PARTY_NOTICES.txt";
const noticesBuildPath = path.join(root, "build", THIRD_PARTY_NOTICES);
const licensePath = path.join(root, "LICENSE");
const nativeDependenciesDocPath = path.join(
  root,
  "docs",
  "NATIVE_DEPENDENCIES.md",
);

function ensureThirdPartyNotices() {
  if (fs.existsSync(noticesBuildPath)) return;
  console.log("  Generating third-party notices...");
  runSilent(`node "${path.join(root, "scripts", "generate-licenses.js")}"`);
  if (!fs.existsSync(noticesBuildPath)) {
    console.error(
      `Missing ${path.relative(root, noticesBuildPath)} after generate-licenses.js`,
    );
    process.exit(1);
  }
}

function installLegalFilesInDir(destDir) {
  ensureThirdPartyNotices();
  fs.mkdirSync(destDir, { recursive: true });
  fs.copyFileSync(noticesBuildPath, path.join(destDir, THIRD_PARTY_NOTICES));
  if (fs.existsSync(licensePath)) {
    fs.copyFileSync(licensePath, path.join(destDir, "LICENSE"));
  }
  if (fs.existsSync(nativeDependenciesDocPath)) {
    fs.copyFileSync(
      nativeDependenciesDocPath,
      path.join(destDir, "NATIVE_DEPENDENCIES.md"),
    );
  }
}

function semverToDebianVersion(semver) {
  const stripped = semver.split("+")[0];
  return stripped.replace("-", "~");
}

function run(cmd, opts = {}) {
  console.log(`  $ ${cmd}`);
  return execSync(cmd, { stdio: "inherit", cwd: root, ...opts });
}

// LZMA-compressed image (macOS 10.15+), smaller than zlib UDZO. See
// scripts/mac-dmg.failures.md.
function assertUlmoDmg(dmgPath) {
  const info = execSync(`hdiutil imageinfo "${dmgPath}"`, { cwd: root, encoding: "utf-8" });
  const format = info.match(/^Format:\s*(\S+)/m)?.[1];
  if (format !== "ULMO") {
    throw new Error(`${path.basename(dmgPath)} is ${format ?? "an unknown format"}, expected ULMO.`);
  }
  run(`hdiutil verify -quiet "${dmgPath}"`);
}

function isNotarizedDmg(dmgPath) {
  if (!fs.existsSync(dmgPath)) return false;
  try {
    execSync(`xcrun stapler validate "${dmgPath}"`, { cwd: root, stdio: "ignore" });
    return true;
  } catch {
    return false;
  }
}

function runSilent(cmd, opts = {}) {
  return execSync(cmd, { cwd: root, encoding: "utf-8", ...opts }).trim();
}

function hasCommand(cmd) {
  try {
    execSync(process.platform === "win32" ? `where ${cmd}` : `which ${cmd}`, {
      stdio: "ignore",
    });
    return true;
  } catch {
    return false;
  }
}

function removeIfExists(filePath) {
  if (fs.existsSync(filePath)) fs.unlinkSync(filePath);
}

function assertWindowsRuntimeDllsPresent(buildDir) {
  const files = fs.readdirSync(buildDir).map((name) => name.toLowerCase());
  const hasVcruntime = files.some((name) => /^vcruntime\d+.*\.dll$/.test(name));
  const hasMsvcp = files.some((name) => /^msvcp\d+.*\.dll$/.test(name));
  const hasHelper = files.includes("dacx-update-helper.exe");

  if (hasVcruntime && hasMsvcp && hasHelper) return;

  console.error("Missing required Windows build outputs.");
  console.error(`Checked: ${buildDir}`);
  if (!hasVcruntime || !hasMsvcp) {
    console.error("Expected files matching vcruntime*.dll and msvcp*.dll.");
  }
  if (!hasHelper) {
    console.error("Expected dacx-update-helper.exe next to dacx.exe.");
  }
  console.error(
    "Fix Windows build packaging before shipping MSI/ZIP (clean machines will fail to launch / self-update).",
  );
  process.exit(1);
}

function ensureWindowsAudioFileIcon(buildDir) {
  if (!fs.existsSync(MUSIC_FILE_ICON_SOURCE_PNG)) {
    console.warn(
      `  ⚠ Missing ${path.relative(root, MUSIC_FILE_ICON_SOURCE_PNG)}; ` +
        "audio files will use the app icon.",
    );
    return null;
  }

  if (!hasCommand("magick")) {
    console.warn(
      "  ⚠ ImageMagick (magick) not found; audio files will use the app icon.",
    );
    return null;
  }

  const outPath = path.join(buildDir, WINDOWS_MUSIC_FILE_ICON_NAME);
  run(
    `magick "${MUSIC_FILE_ICON_SOURCE_PNG}" ` +
      "-define icon:auto-resize=16,24,32,48,64,128,256 " +
      `"${outPath}"`,
  );
  console.log(`  ✓ ${WINDOWS_MUSIC_FILE_ICON_NAME}`);
  return WINDOWS_MUSIC_FILE_ICON_NAME;
}

function ensureMacAudioFileIconInBundle(appBundle) {
  if (!fs.existsSync(MUSIC_FILE_ICON_SOURCE_PNG)) {
    console.warn(
      `  ⚠ Missing ${path.relative(root, MUSIC_FILE_ICON_SOURCE_PNG)}; ` +
        "audio files will use the default document icon.",
    );
    return false;
  }

  const resourcesDir = path.join(appBundle, "Contents", "Resources");
  fs.mkdirSync(resourcesDir, { recursive: true });
  const outPath = path.join(resourcesDir, MACOS_MUSIC_FILE_ICON_NAME);

  if (hasCommand("magick")) {
    run(`magick "${MUSIC_FILE_ICON_SOURCE_PNG}" "${outPath}"`);
    console.log(`  ✓ ${MACOS_MUSIC_FILE_ICON_NAME}`);
    return true;
  }

  if (hasCommand("iconutil") && hasCommand("sips")) {
    const iconsetDir = path.join(root, "build", "mac-audio-icon.iconset");
    if (fs.existsSync(iconsetDir)) {
      fs.rmSync(iconsetDir, { recursive: true, force: true });
    }
    fs.mkdirSync(iconsetDir, { recursive: true });

    const iconsetOutputs = [
      ["icon_16x16.png", 16],
      ["icon_16x16@2x.png", 32],
      ["icon_32x32.png", 32],
      ["icon_32x32@2x.png", 64],
      ["icon_128x128.png", 128],
      ["icon_128x128@2x.png", 256],
      ["icon_256x256.png", 256],
      ["icon_256x256@2x.png", 512],
      ["icon_512x512.png", 512],
      ["icon_512x512@2x.png", 1024],
    ];

    for (const [fileName, size] of iconsetOutputs) {
      run(
        `sips -z ${size} ${size} "${MUSIC_FILE_ICON_SOURCE_PNG}" ` +
          `--out "${path.join(iconsetDir, fileName)}"`,
      );
    }

    run(`iconutil -c icns "${iconsetDir}" -o "${outPath}"`);
    fs.rmSync(iconsetDir, { recursive: true, force: true });
    console.log(`  ✓ ${MACOS_MUSIC_FILE_ICON_NAME}`);
    return true;
  }

  console.warn(
    "  ⚠ Could not generate macOS audio file icon " +
      "(needs ImageMagick or sips+iconutil).",
  );
  return false;
}

function escapePowerShellSingleQuoted(value) {
  return String(value).replace(/'/g, "''");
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

function resolveCommandFromPath(cmd) {
  try {
    if (process.platform === "win32") {
      const output = execSync(`where ${cmd}`, {
        cwd: root,
        encoding: "utf-8",
        stdio: ["ignore", "pipe", "ignore"],
      })
        .split(/\r?\n/)
        .map((line) => line.trim())
        .filter(Boolean);
      return output[0] || null;
    }
    const output = execSync(`which ${cmd}`, {
      cwd: root,
      encoding: "utf-8",
      stdio: ["ignore", "pipe", "ignore"],
    }).trim();
    return output || null;
  } catch {
    return null;
  }
}

function firstExistingPath(paths) {
  for (const p of paths) {
    if (!p) continue;
    if (fs.existsSync(p)) return p;
  }
  return null;
}

function findWindowsDirByPrefix(baseDir, prefixRegex) {
  try {
    return fs
      .readdirSync(baseDir, { withFileTypes: true })
      .filter((entry) => entry.isDirectory() && prefixRegex.test(entry.name))
      .map((entry) => path.join(baseDir, entry.name))
      .sort((a, b) => b.localeCompare(a));
  } catch {
    return [];
  }
}

function resolveWixV4PlusTool() {
  if (process.env.WIX_BIN) {
    const wixExe = path.join(process.env.WIX_BIN, "wix.exe");
    if (fs.existsSync(wixExe)) return wixExe;
  }
  return resolveCommandFromPath("wix");
}

function getWixMajorVersion(wixPath) {
  try {
    const output = execSync(`"${wixPath}" --version`, {
      encoding: "utf-8",
      stdio: ["ignore", "pipe", "ignore"],
    }).trim();
    const match = output.match(/^(\d+)\./);
    return match ? parseInt(match[1], 10) : 4;
  } catch {
    return 4;
  }
}

function toWindowsPath(inputPath) {
  return path.resolve(inputPath).replace(/\//g, "\\");
}

function signWindowsArtifact(filePath) {
  if (skipWindowsCodeSigning) {
    console.warn(`  SKIP_WIN_CODESIGN=1; leaving unsigned: ${filePath}`);
    return;
  }
  const script = path.join(root, "scripts", "windows-artifact-sign.ps1");
  run(
    `powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass ` +
      `-File "${script}" -FilePath "${filePath}"`,
  );
}

function escapeXmlAttr(value) {
  return String(value)
    .replace(/&/g, "&amp;")
    .replace(/"/g, "&quot;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;");
}

function renderWixV4FileAssociationComponent(audioIconFileName) {
  const audioIconValue = audioIconFileName
    ? `[INSTALLFOLDER]${audioIconFileName},0`
    : "[INSTALLFOLDER]dacx.exe,0";
  const lines = [
    '      <Component Id="CMP_FILE_ASSOC" Guid="*">',
    '        <RegistryKey Root="HKLM" Key="Software\\\\Classes\\\\Dacx.Audio">',
    '          <RegistryValue Type="string" Value="Dacx Audio File" KeyPath="yes" />',
    "        </RegistryKey>",
    '        <RegistryKey Root="HKLM" Key="Software\\\\Classes\\\\Dacx.Audio\\\\DefaultIcon">',
    `          <RegistryValue Type="string" Value="${audioIconValue}" />`,
    "        </RegistryKey>",
    '        <RegistryKey Root="HKLM" Key="Software\\\\Classes\\\\Dacx.Audio\\\\shell\\\\open\\\\command">',
    '          <RegistryValue Type="string" Value="&quot;[INSTALLFOLDER]dacx.exe&quot; &quot;%1&quot;" />',
    "        </RegistryKey>",
    '        <RegistryKey Root="HKLM" Key="Software\\\\Classes\\\\Dacx.Video">',
    '          <RegistryValue Type="string" Value="Dacx Video File" />',
    "        </RegistryKey>",
    '        <RegistryKey Root="HKLM" Key="Software\\\\Classes\\\\Dacx.Video\\\\DefaultIcon">',
    '          <RegistryValue Type="string" Value="[INSTALLFOLDER]dacx.exe,0" />',
    "        </RegistryKey>",
    '        <RegistryKey Root="HKLM" Key="Software\\\\Classes\\\\Dacx.Video\\\\shell\\\\open\\\\command">',
    '          <RegistryValue Type="string" Value="&quot;[INSTALLFOLDER]dacx.exe&quot; &quot;%1&quot;" />',
    "        </RegistryKey>",
    '        <RegistryKey Root="HKLM" Key="Software\\\\Classes\\\\Applications\\\\dacx.exe\\\\shell\\\\open\\\\command">',
    '          <RegistryValue Type="string" Value="&quot;[INSTALLFOLDER]dacx.exe&quot; &quot;%1&quot;" />',
    "        </RegistryKey>",
  ];

  for (const ext of SUPPORTED_MEDIA_EXTENSIONS) {
    lines.push(
      `        <RegistryKey Root="HKLM" Key="Software\\Classes\\Applications\\dacx.exe\\SupportedTypes">`,
    );
    lines.push(
      `          <RegistryValue Name=".${ext}" Type="string" Value="" />`,
    );
    lines.push("        </RegistryKey>");
  }

  for (const ext of AUDIO_EXTENSIONS) {
    lines.push(
      `        <RegistryKey Root="HKLM" Key="Software\\Classes\\.${ext}\\OpenWithProgids">`,
    );
    lines.push(
      '          <RegistryValue Name="Dacx.Audio" Type="string" Value="" />',
    );
    lines.push("        </RegistryKey>");
  }

  for (const ext of VIDEO_EXTENSIONS) {
    lines.push(
      `        <RegistryKey Root="HKLM" Key="Software\\Classes\\.${ext}\\OpenWithProgids">`,
    );
    lines.push(
      '          <RegistryValue Name="Dacx.Video" Type="string" Value="" />',
    );
    lines.push("        </RegistryKey>");
  }

  lines.push(
    '        <RegistryKey Root="HKLM" Key="Software\\\\Classes\\\\Dacx.Playlist">',
  );
  lines.push('          <RegistryValue Type="string" Value="Dacx Playlist" />');
  lines.push("        </RegistryKey>");
  lines.push(
    '        <RegistryKey Root="HKLM" Key="Software\\\\Classes\\\\Dacx.Playlist\\\\DefaultIcon">',
  );
  lines.push(
    `          <RegistryValue Type="string" Value="${audioIconValue}" />`,
  );
  lines.push("        </RegistryKey>");
  lines.push(
    '        <RegistryKey Root="HKLM" Key="Software\\\\Classes\\\\Dacx.Playlist\\\\shell\\\\open\\\\command">',
  );
  lines.push(
    '          <RegistryValue Type="string" Value="&quot;[INSTALLFOLDER]dacx.exe&quot; &quot;%1&quot;" />',
  );
  lines.push("        </RegistryKey>");

  for (const ext of PLAYLIST_EXTENSIONS) {
    lines.push(
      `        <RegistryKey Root="HKLM" Key="Software\\Classes\\.${ext}\\OpenWithProgids">`,
    );
    lines.push(
      '          <RegistryValue Name="Dacx.Playlist" Type="string" Value="" />',
    );
    lines.push("        </RegistryKey>");
  }

  lines.push("      </Component>");
  return lines.join("\n");
}

const DACX_APP_USER_MODEL_ID = "run.rosie.dacx";

function renderWixStartMenuShortcutTree({ indent }) {
  // No Shortcut Icon= / MSI Icon table. That cache is keyed by ProductCode, so
  // taskbar pins go generic after upgrade. Windows reads the icon from dacx.exe.
  return [
    `${indent}<Directory Name="Dacx">`,
    `${indent}  <Component Id="CMP_START_MENU_SHORTCUT" Guid="*">`,
    `${indent}    <Shortcut`,
    `${indent}      Id="StartMenuShortcut"`,
    `${indent}      Name="Dacx"`,
    `${indent}      Description="Dacx media player"`,
    `${indent}      Target="[INSTALLFOLDER]dacx.exe"`,
    `${indent}      WorkingDirectory="INSTALLFOLDER">`,
    `${indent}      <ShortcutProperty Key="System.AppUserModel.ID" Value="${DACX_APP_USER_MODEL_ID}" />`,
    `${indent}    </Shortcut>`,
    `${indent}    <RemoveFolder Id="RemoveDacxStartMenuFolder" On="uninstall" />`,
    `${indent}    <RegistryValue Root="HKLM" Key="Software\\run.rosie\\Dacx" Name="StartMenuShortcut" Type="integer" Value="1" KeyPath="yes" />`,
    `${indent}  </Component>`,
    `${indent}</Directory>`,
  ].join("\n");
}

function renderWixApplicationSearchRegistrationComponent({ indent }) {
  // App identity only; open command + SupportedTypes live in CMP_FILE_ASSOC
  // so we never write the same shell\open\command key twice (quoted vs not).
  return [
    `${indent}<Component Id="CMP_APP_SEARCH_REGISTRATION" Guid="*">`,
    `${indent}  <RegistryKey Root="HKLM" Key="Software\\Classes\\Applications\\dacx.exe">`,
    `${indent}    <RegistryValue Type="string" Value="Dacx" KeyPath="yes" />`,
    `${indent}    <RegistryValue Name="FriendlyAppName" Type="string" Value="Dacx" />`,
    `${indent}    <RegistryValue Name="ApplicationDescription" Type="string" Value="Dacx media player" />`,
    `${indent}  </RegistryKey>`,
    `${indent}</Component>`,
  ].join("\n");
}

function assertNoUnwantedNativeLibs(bundleDir) {
  const unwanted = checkUnwantedNativeLibs(bundleDir);
  if (unwanted.passed) return;
  for (const failure of unwanted.failures) console.error(failure);
  console.error(
    "Remove dartjni from the bundle and confirm CMAKE_DISABLE_FIND_PACKAGE_JNI is set in the desktop CMake shell, then rebuild.",
  );
  process.exit(1);
}

function listFilesRecursive(baseDir) {
  const out = [];

  function walk(currentDir) {
    for (const entry of fs.readdirSync(currentDir, { withFileTypes: true })) {
      const full = path.join(currentDir, entry.name);
      if (entry.isDirectory()) {
        walk(full);
      } else if (entry.isFile()) {
        out.push(full);
      }
    }
  }

  walk(baseDir);
  return out;
}

// ── Windows ────────────────────────────────────────────────────

async function packageWindows() {
  const windowsBuildRoot = path.join(root, "build", "windows", "x64");
  const buildDir = path.join(
    windowsBuildRoot,
    "runner",
    "Release",
  );
  if (!fs.existsSync(buildDir)) {
    console.error(`Build directory not found: ${buildDir}`);
    console.error("Run 'npm run build:win' first.");
    process.exit(1);
  }
  const resolvedLibmpv = await resolveLibmpvFiles("win-x64", { rootDir: root });
  const libmpvStageDir = path.join(windowsBuildRoot, "libmpv");

  assertWindowsRuntimeDllsPresent(buildDir);
  assertNoUnwantedNativeLibs(buildDir);
  const audioIconFileName = ensureWindowsAudioFileIcon(buildDir);
  installLegalFilesInDir(buildDir);

  // Ensure a leftover portable.txt from older packaging never lands in the MSI.
  removeIfExists(path.join(buildDir, "portable.txt"));

  // MSI only; Windows portable ZIP is no longer shipped (unsupported).
  runWindowsMsiAfterLibmpvCheck(
    libmpvStageDir,
    buildDir,
    resolvedLibmpv,
    () => buildWindowsMsiInstaller(buildDir, audioIconFileName),
  );
  console.log("  ✓ Dacx-Windows-x64.msi (portable ZIP not packaged)");
}

function buildWindowsMsiInstaller(buildDir, audioIconFileName) {
  // WiX v4+ only (release VMs use the .NET global `wix` tool).
  const wixV4Path = resolveWixV4PlusTool();
  if (wixV4Path) {
    buildWindowsMsiInstallerV4(buildDir, wixV4Path, audioIconFileName);
    return;
  }

  console.error("WiX v4+ tools were not found (WiX v3 fallback removed).");
  console.error("Install WiX v7 (.NET global tool):");
  console.error("  dotnet tool install -g wix --version 7.0.0");
  console.error("  wix eula accept wix7");
  console.error("Or set WIX_BIN to the directory containing wix.exe.");
  process.exit(1);
}

function buildWindowsMsiInstallerV4(buildDir, wixPath, audioIconFileName) {
  const outName = "Dacx-Windows-x64.msi";
  const outPath = path.join(releaseDir, outName);
  removeIfExists(outPath);

  const installerDir = path.join(root, "build", "win-installer");
  fs.mkdirSync(installerDir, { recursive: true });
  const wxsPath = path.join(installerDir, "dacx-installer.wxs");

  writeWindowsWixV4Source(buildDir, wxsPath, audioIconFileName);

  const majorVersion = getWixMajorVersion(wixPath);
  const acceptEulaFlag = majorVersion >= 7 ? " -acceptEula wix7" : "";
  run(
    `"${wixPath}" build${acceptEulaFlag} -arch x64 -pdbType none` +
      ` -out "${toWindowsPath(outPath)}" "${toWindowsPath(wxsPath)}"`,
  );

  if (!fs.existsSync(outPath)) {
    console.error(`WiX did not produce expected output: ${outPath}`);
    process.exit(1);
  }

  // Clean up stale WiX byproducts (e.g. .wixpdb, .msix) from the output directory
  const outDir = path.dirname(outPath);
  const outBase = path.basename(outPath, path.extname(outPath));
  for (const staleExt of [".wixpdb", ".msix"]) {
    const stale = path.join(outDir, outBase + staleExt);
    removeIfExists(stale);
  }

  signWindowsArtifact(outPath);
  console.log(`  ✓ ${outName}`);
}

function writeWindowsWixV4Source(buildDir, wxsPath, audioIconFileName) {
  const files = listFilesRecursive(buildDir)
    .map((absolutePath) => {
      const rel = path.relative(buildDir, absolutePath).replace(/\\/g, "/");
      const relDir =
        path.posix.dirname(rel) === "." ? "" : path.posix.dirname(rel);
      return { absolutePath, rel, relDir };
    })
    .sort((a, b) => a.rel.localeCompare(b.rel));

  const relDirs = new Set([""]);
  for (const file of files) {
    const parts = file.relDir ? file.relDir.split("/") : [];
    let acc = "";
    for (const part of parts) {
      acc = acc ? `${acc}/${part}` : part;
      relDirs.add(acc);
    }
  }

  const dirIdByRel = new Map([["", "INSTALLFOLDER"]]);
  let dirCounter = 1;
  for (const relDir of Array.from(relDirs).sort((a, b) => a.localeCompare(b))) {
    if (!relDir) continue;
    dirIdByRel.set(relDir, `DIR_${String(dirCounter).padStart(4, "0")}`);
    dirCounter += 1;
  }

  const rootNode = {
    name: "",
    relDir: "",
    id: "INSTALLFOLDER",
    children: new Map(),
  };
  for (const relDir of Array.from(relDirs).sort((a, b) => a.localeCompare(b))) {
    if (!relDir) continue;
    const parts = relDir.split("/");
    let node = rootNode;
    let acc = "";
    for (const part of parts) {
      acc = acc ? `${acc}/${part}` : part;
      if (!node.children.has(part)) {
        node.children.set(part, {
          name: part,
          relDir: acc,
          id: dirIdByRel.get(acc),
          children: new Map(),
        });
      }
      node = node.children.get(part);
    }
  }

  const componentsByDir = new Map();
  const fileComponentIds = [];
  files.forEach((file, index) => {
    const idx = String(index + 1).padStart(4, "0");
    const componentId = `CMP_FILE_${idx}`;
    const fileId = `FIL_${idx}`;
    fileComponentIds.push(componentId);

    // WiX v4+: no Win64="yes"; platform is inferred from -arch x64 at build time.
    const componentLines = [
      `<Component Id="${componentId}" Guid="*">`,
      `  <File Id="${fileId}" Source="${escapeXmlAttr(toWindowsPath(file.absolutePath))}" KeyPath="yes" />`,
      `</Component>`,
    ];

    const list = componentsByDir.get(file.relDir) || [];
    list.push(componentLines);
    componentsByDir.set(file.relDir, list);
  });

  function renderDirectoryContents(node, indent) {
    const lines = [];

    const components = componentsByDir.get(node.relDir) || [];
    for (const block of components) {
      for (const line of block) {
        lines.push(`${indent}${line}`);
      }
    }

    const children = Array.from(node.children.values()).sort((a, b) =>
      a.name.localeCompare(b.name),
    );
    for (const child of children) {
      lines.push(
        `${indent}<Directory Id="${child.id}" Name="${escapeXmlAttr(child.name)}">`,
      );
      lines.push(...renderDirectoryContents(child, `${indent}  `));
      lines.push(`${indent}</Directory>`);
    }

    return lines;
  }

  const appIconCandidates = [
    path.join(root, "assets", "icon", "icon.ico"),
    path.join(root, "windows", "runner", "resources", "app_icon.ico"),
  ];
  const appIconPath = appIconCandidates.find((p) => fs.existsSync(p));
  const hasAppIcon = appIconPath != null;
  const msiVersion = toMsiVersion(VERSION);
  const iconBlock = hasAppIcon
    ? [
        `    <Icon Id="AppIcon.ico" SourceFile="${escapeXmlAttr(toWindowsPath(appIconPath))}" />`,
        `    <Property Id="ARPPRODUCTICON" Value="AppIcon.ico" />`,
      ].join("\n")
    : "";

  const componentRefs = [
    ...fileComponentIds.map((id) => `      <ComponentRef Id="${id}" />`),
    '      <ComponentRef Id="CMP_FILE_ASSOC" />',
    '      <ComponentRef Id="CMP_START_MENU_SHORTCUT" />',
    '      <ComponentRef Id="CMP_APP_SEARCH_REGISTRATION" />',
  ].join("\n");

  // WiX v4+ schema: <Package> replaces the v3 <Product>+<Package> pair.
  // Scope="perMachine" replaces InstallScope="perMachine"; Platform moved to CLI (-arch x64).
  // StandardDirectory replaces manual TARGETDIR/ProgramFiles64Folder definitions.
  const wixSource = `<?xml version="1.0" encoding="UTF-8"?>
<Wix xmlns="http://wixtoolset.org/schemas/v4/wxs">
  <Package
    Name="Dacx"
    Language="1033"
    Version="${msiVersion}"
    Manufacturer="run.rosie"
    UpgradeCode="{D8D4A9F8-084A-4A7C-9713-3BC4F78E2A93}"
    Scope="perMachine">
    <MajorUpgrade DowngradeErrorMessage="A newer version of [ProductName] is already installed." />
    <MediaTemplate EmbedCab="yes" />
${iconBlock}
    <Feature Id="ProductFeature" Title="Dacx" Level="1">
${componentRefs}
    </Feature>
  </Package>

  <Fragment>
    <StandardDirectory Id="ProgramFiles64Folder">
      <Directory Id="INSTALLFOLDER" Name="Dacx">
${renderWixV4FileAssociationComponent(audioIconFileName)}
${renderDirectoryContents(rootNode, "        ").join("\n")}
      </Directory>
    </StandardDirectory>
  </Fragment>

  <Fragment>
    <StandardDirectory Id="ProgramMenuFolder">
${renderWixStartMenuShortcutTree({ indent: "      " })}
    </StandardDirectory>
  </Fragment>

  <Fragment>
    <DirectoryRef Id="INSTALLFOLDER">
${renderWixApplicationSearchRegistrationComponent({ indent: "      " })}
    </DirectoryRef>
  </Fragment>
</Wix>
`;

  fs.writeFileSync(wxsPath, wixSource);
}

// ── macOS ──────────────────────────────────────────────────────

function packageMac() {
  const buildAppBundle = path.join(
    root,
    "build",
    "macos",
    "Build",
    "Products",
    "Release",
    "Dacx.app",
  );
  if (!fs.existsSync(buildAppBundle)) {
    console.error(`App bundle not found: ${buildAppBundle}`);
    console.error("Run 'npm run build:mac' first.");
    process.exit(1);
  }

  // The local package path adds resources after Flutter's build has completed.
  // Work on a disposable copy so the build product keeps its original seal,
  // then ad-hoc sign the prepared copy so nested frameworks and the main app
  // share a usable unsigned identity. Developer ID releases use mac-codesign.sh.
  const packageWorkspace = fs.mkdtempSync(
    path.join(root, "build", "macos-package-"),
  );
  const appBundle = path.join(packageWorkspace, "Dacx.app");
  try {
    run(`ditto "${buildAppBundle}" "${appBundle}"`);
    ensureMacAudioFileIconInBundle(appBundle);
    const macResources = path.join(appBundle, "Contents", "Resources");
    installLegalFilesInDir(macResources);
    run(`codesign --force --deep --sign - --timestamp=none "${appBundle}"`);
    run(`codesign --verify --deep --strict "${appBundle}"`);

    // 1. Zip (may already exist from mac-codesign.sh)
    const codesignZipPattern = /^dacx-(?:.*-)?macos\.zip$/i;
    const existing = fs
      .readdirSync(releaseDir)
      .filter((f) => codesignZipPattern.test(f));
    const explicitUnsignedQa = process.env.APPLE_SIGNING_IDENTITY === "";
    if (existing.length > 0 && !explicitUnsignedQa) {
      console.log(`  ✓ ${existing[0]} (from mac-codesign.sh)`);
    } else {
      const zipName = "Dacx-macOS.zip";
      const zipPath = path.join(releaseDir, zipName);
      removeIfExists(zipPath);
      run(`ditto -c -k --keepParent "${appBundle}" "${zipPath}"`);
      console.log(`  ✓ ${zipName} (unsigned)`);
    }

    // 2. DMG
    const dmgName = "Dacx-macOS.dmg";
    const dmgPath = path.join(releaseDir, dmgName);
    // Never replace the notarized image from mac-codesign.sh with one holding
    // this ad-hoc-signed copy. See scripts/mac-dmg.failures.md.
    if (!explicitUnsignedQa && isNotarizedDmg(dmgPath)) {
      console.log(`  ✓ ${dmgName} (notarized, from mac-codesign.sh; delete it to rebuild)`);
      return;
    }
    removeIfExists(dmgPath);

    const dmgStage = path.join(packageWorkspace, "dmg-stage");
    fs.mkdirSync(dmgStage, { recursive: true });

    // Copy app bundle and create Applications symlink
    run(`cp -R "${appBundle}" "${dmgStage}/Dacx.app"`);
    run(`ln -s /Applications "${dmgStage}/Applications"`);

    // Create DMG
    run(
      `hdiutil create -volname "Dacx" -srcfolder "${dmgStage}" ` +
        `-ov -format ULMO "${dmgPath}"`,
    );
    assertUlmoDmg(dmgPath);

    // If we have a signing identity, sign the DMG too
    if (process.env.APPLE_SIGNING_IDENTITY) {
      run(
        `codesign --force --sign "${process.env.APPLE_SIGNING_IDENTITY}" "${dmgPath}"`,
      );
      console.log(`  ✓ ${dmgName} (signed)`);
    } else {
      console.log(`  ✓ ${dmgName}`);
    }
  } finally {
    fs.rmSync(packageWorkspace, { recursive: true, force: true });
  }
}

// ── Linux ──────────────────────────────────────────────────────

async function packageLinux() {
  const buildDir = path.join(
    root,
    "build",
    "linux",
    "x64",
    "release",
    "bundle",
  );
  if (!fs.existsSync(buildDir)) {
    console.error(`Build directory not found: ${buildDir}`);
    console.error("Run 'npm run build:linux' first.");
    process.exit(1);
  }
  assertNoUnwantedNativeLibs(buildDir);
  removeRetiredLinuxPackages();

  const packagingDir = path.join(root, "linux", "packaging");
  const desktopFile = path.join(packagingDir, "dacx.desktop");
  // Use the first PNG icon found in assets, or fall back to a placeholder path
  const iconFile = findIcon();
  installLegalFilesInDir(buildDir);

  // 1.1.0 ships the portable Linux formats only. The retired builders below
  // remain dormant for recovery of historical package installations.
  const portableBundle = await stagePortableLinuxBundle(buildDir);

  const tarName = "Dacx-Linux-x86_64.tar.gz";
  const tarPath = path.join(releaseDir, tarName);
  removeIfExists(tarPath);
  run(
    `tar -czf "${tarPath}" -C "${path.dirname(portableBundle)}" "${path.basename(portableBundle)}"`,
  );
  console.log(`  ✓ ${tarName}`);

  buildAppImage(portableBundle, desktopFile, iconFile);

  buildFlatpak(portableBundle);
  removeRetiredLinuxPackages();
}

function removeRetiredLinuxPackages() {
  if (!fs.existsSync(releaseDir)) return;
  for (const entry of fs.readdirSync(releaseDir)) {
    if (!/\.(?:deb|rpm)(?:\.(?:asc|sig|sha256))?$/iu.test(entry)) continue;
    fs.rmSync(path.join(releaseDir, entry), { recursive: true, force: true });
  }
}

async function stagePortableLinuxBundle(buildDir) {
  const portableRoot = path.join(root, "build", "linux-portable");
  const portableBundle = path.join(portableRoot, "bundle");
  if (fs.existsSync(portableRoot)) {
    fs.rmSync(portableRoot, { recursive: true });
  }
  copyDirSync(buildDir, portableBundle);
  if (!hasCommand("ldd")) {
    console.error("ldd is required to vendor libmpv into AppImage/tar/Flatpak.");
    process.exit(1);
  }
  if (!hasCommand("patchelf")) {
    console.error(
      "patchelf is required to vendor libmpv into AppImage/tar/Flatpak.",
    );
    console.error("  Install: sudo apt-get install -y patchelf");
    process.exit(1);
  }
  await vendorLinuxNativeLibs(portableBundle);
  return portableBundle;
}

function findIcon() {
  // Check common icon locations
  const candidates = [
    path.join(root, "assets", "icon", "icon.png"),
    path.join(root, "assets", "icon.png"),
    path.join(root, "linux", "packaging", "icon.png"),
    // Flutter's default icon location on Linux
    path.join(root, "linux", "flutter", "generated_plugin_registrant.h"), // just to find the linux dir
  ];

  for (const c of candidates) {
    if (fs.existsSync(c) && c.endsWith(".png")) return c;
  }

  // If no icon found, warn and return null
  console.warn("  ⚠ No icon.png found; the AppImage will lack an icon.");
  console.warn("    Place a 256x256+ PNG at assets/icon/icon.png");
  return null;
}

/** Install all sizes under linux/packaging/icons/hicolor into a share root. */
function installHicolorIcons(shareRoot, fallbackIconFile) {
  const hicolorSrc = path.join(root, "linux", "packaging", "icons", "hicolor");
  let installed = 0;
  if (fs.existsSync(hicolorSrc)) {
    for (const size of fs.readdirSync(hicolorSrc)) {
      const src = path.join(hicolorSrc, size, "apps", "dacx.png");
      if (!fs.existsSync(src)) continue;
      const destDir = path.join(shareRoot, "icons", "hicolor", size, "apps");
      fs.mkdirSync(destDir, { recursive: true });
      fs.copyFileSync(src, path.join(destDir, "dacx.png"));
      installed++;
    }
  }
  if (installed > 0) return;
  if (!fallbackIconFile) return;
  const destDir = path.join(shareRoot, "icons", "hicolor", "256x256", "apps");
  fs.mkdirSync(destDir, { recursive: true });
  fs.copyFileSync(fallbackIconFile, path.join(destDir, "dacx.png"));
}

// Dormant legacy builders: retained for maintainer recovery, never called by
// the normal release path after the 1.1.0 DEB/RPM retirement.
function buildDeb(buildDir, desktopFile, iconFile) {
  if (!hasCommand("dpkg-deb")) {
    console.warn("  ⚠ dpkg-deb not found; skipping .deb");
    return;
  }

  const debRoot = path.join(root, "build", "deb-stage");
  if (fs.existsSync(debRoot)) fs.rmSync(debRoot, { recursive: true });

  // Create directory structure
  const optDir = path.join(debRoot, "opt", "dacx");
  const binDir = path.join(debRoot, "usr", "bin");
  const appsDir = path.join(debRoot, "usr", "share", "applications");
  const shareRoot = path.join(debRoot, "usr", "share");
  const docDir = path.join(debRoot, "usr", "share", "doc", "dacx");
  const debianDir = path.join(debRoot, "DEBIAN");

  fs.mkdirSync(optDir, { recursive: true });
  fs.mkdirSync(binDir, { recursive: true });
  fs.mkdirSync(appsDir, { recursive: true });
  fs.mkdirSync(docDir, { recursive: true });
  fs.mkdirSync(debianDir, { recursive: true });

  // Copy bundle to /opt/dacx
  copyDirSync(buildDir, optDir);

  // Create /usr/bin/dacx symlink script
  fs.writeFileSync(
    path.join(binDir, "dacx"),
    '#!/bin/sh\nexec /opt/dacx/dacx "$@"\n',
    { mode: 0o755 },
  );

  // Copy desktop file
  if (fs.existsSync(desktopFile)) {
    // Update Exec path for installed location
    let desktop = fs.readFileSync(desktopFile, "utf-8");
    desktop = desktop.replace(/^Exec=.*$/m, "Exec=/opt/dacx/dacx %U");
    fs.writeFileSync(path.join(appsDir, "dacx.desktop"), desktop);
  }

  installHicolorIcons(shareRoot, iconFile);

  installLegalFilesInDir(docDir);

  // Generate control file from template
  const controlTemplate = path.join(
    root,
    "linux",
    "packaging",
    "control.template",
  );
  if (fs.existsSync(controlTemplate)) {
    let control = fs.readFileSync(controlTemplate, "utf-8");
    control = control.replace(
      /\{\{VERSION\}\}/g,
      semverToDebianVersion(VERSION),
    );
    // Remove the shebang line if present (it's a template marker, not a real script)
    control = control.replace(/^#!.*\n/, "");
    // Calculate installed size in KB
    const sizeKB = Math.ceil(getDirSizeBytes(optDir) / 1024);
    control += `Installed-Size: ${sizeKB}\n`;
    fs.writeFileSync(path.join(debianDir, "control"), control);
  }

  const debName = "Dacx-Linux-amd64.deb";
  const debPath = path.join(releaseDir, debName);
  removeIfExists(debPath);
  run(`dpkg-deb --build --root-owner-group "${debRoot}" "${debPath}"`);

  // Cleanup
  fs.rmSync(debRoot, { recursive: true });
  console.log(`  ✓ ${debName}`);
}

function semverToRpmVersionRelease(semver) {
  // Strip semver build metadata (after '+'); RPM disallows '+' in Version.
  const stripped = semver.split("+")[0];
  const dashIdx = stripped.indexOf("-");
  if (dashIdx < 0) {
    return { version: stripped, release: "1" };
  }
  const ver = stripped.substring(0, dashIdx);
  const pre = stripped.substring(dashIdx + 1).replace(/[^A-Za-z0-9.]/g, ".");
  return { version: ver, release: `0.${pre}` };
}

function buildRpm(buildDir, desktopFile, iconFile) {
  if (!hasCommand("rpmbuild")) {
    console.warn("  ⚠ rpmbuild not found; skipping .rpm");
    return;
  }

  const { version: rpmVersion, release: rpmRelease } =
    semverToRpmVersionRelease(VERSION);

  const rpmRoot = path.join(root, "build", "rpm-stage");
  if (fs.existsSync(rpmRoot)) fs.rmSync(rpmRoot, { recursive: true });

  // rpmbuild directory structure
  const buildroot = path.join(
    rpmRoot,
    "BUILDROOT",
    `dacx-${rpmVersion}-${rpmRelease}.x86_64`,
  );
  const specsDir = path.join(rpmRoot, "SPECS");
  const rpmsDir = path.join(rpmRoot, "RPMS");

  const optDir = path.join(buildroot, "opt", "dacx");
  const binDir = path.join(buildroot, "usr", "bin");
  const appsDir = path.join(buildroot, "usr", "share", "applications");
  const shareRoot = path.join(buildroot, "usr", "share");
  const docDir = path.join(buildroot, "usr", "share", "doc", "dacx");

  fs.mkdirSync(optDir, { recursive: true });
  fs.mkdirSync(binDir, { recursive: true });
  fs.mkdirSync(appsDir, { recursive: true });
  fs.mkdirSync(docDir, { recursive: true });
  fs.mkdirSync(specsDir, { recursive: true });
  fs.mkdirSync(rpmsDir, { recursive: true });

  // Copy bundle
  copyDirSync(buildDir, optDir);

  // Launcher script
  fs.writeFileSync(
    path.join(binDir, "dacx"),
    '#!/bin/sh\nexec /opt/dacx/dacx "$@"\n',
    { mode: 0o755 },
  );

  // Desktop file
  if (fs.existsSync(desktopFile)) {
    let desktop = fs.readFileSync(desktopFile, "utf-8");
    desktop = desktop.replace(/^Exec=.*$/m, "Exec=/opt/dacx/dacx %U");
    fs.writeFileSync(path.join(appsDir, "dacx.desktop"), desktop);
  }

  installHicolorIcons(shareRoot, iconFile);

  installLegalFilesInDir(docDir);

  // Generate spec from template
  const specTemplate = path.join(
    root,
    "linux",
    "packaging",
    "dacx.spec.template",
  );
  if (fs.existsSync(specTemplate)) {
    let spec = fs.readFileSync(specTemplate, "utf-8");
    spec = spec.replace(/\{\{VERSION\}\}/g, rpmVersion);
    spec = spec.replace(/\{\{RELEASE\}\}/g, rpmRelease);
    fs.writeFileSync(path.join(specsDir, "dacx.spec"), spec);
  }

  const rpmName = "Dacx-Linux-x86_64.rpm";
  const rpmPath = path.join(releaseDir, rpmName);
  removeIfExists(rpmPath);

  run(
    `rpmbuild --define "_topdir ${rpmRoot}" ` +
      `--define "buildroot ${buildroot}" ` +
      `--target x86_64 -bb "${path.join(specsDir, "dacx.spec")}"`,
  );

  // Find the built RPM and move it
  const builtRpms = findFiles(rpmsDir, ".rpm");
  if (builtRpms.length > 0) {
    fs.copyFileSync(builtRpms[0], rpmPath);
    console.log(`  ✓ ${rpmName}`);
  } else {
    console.warn("  ⚠ rpmbuild succeeded but no .rpm found in output");
  }

  // Cleanup
  fs.rmSync(rpmRoot, { recursive: true });
}

function buildAppImage(buildDir, desktopFile, iconFile) {
  // Check for appimagetool
  const toolName = hasCommand("appimagetool") ? "appimagetool" : null;
  const envTool = process.env.APPIMAGETOOL;
  const appimageToolCmd = envTool || toolName;

  if (!appimageToolCmd) {
    console.warn("  ⚠ appimagetool not found; skipping .AppImage");
    console.warn(
      "    Install from: https://github.com/AppImage/appimagetool/releases",
    );
    console.warn("    Or set APPIMAGETOOL=/path/to/appimagetool in .env");
    return;
  }

  const appDir = path.join(root, "build", "AppDir");
  if (fs.existsSync(appDir)) fs.rmSync(appDir, { recursive: true });

  // AppDir structure
  const optDir = path.join(appDir, "opt", "dacx");
  const binDir = path.join(appDir, "usr", "bin");
  const appsDir = path.join(appDir, "usr", "share", "applications");
  const shareRoot = path.join(appDir, "usr", "share");

  fs.mkdirSync(optDir, { recursive: true });
  fs.mkdirSync(binDir, { recursive: true });
  fs.mkdirSync(appsDir, { recursive: true });

  // Copy bundle
  copyDirSync(buildDir, optDir);

  // Launcher script at usr/bin
  fs.writeFileSync(
    path.join(binDir, "dacx"),
    '#!/bin/sh\nHERE="$(dirname "$(readlink -f "$0")")"\nexec "$HERE/../../opt/dacx/dacx" "$@"\n',
    { mode: 0o755 },
  );

  // Desktop file at root and usr/share
  if (fs.existsSync(desktopFile)) {
    let desktop = fs.readFileSync(desktopFile, "utf-8");
    desktop = desktop.replace(/^Exec=.*$/m, "Exec=dacx %U");
    fs.writeFileSync(path.join(appDir, "dacx.desktop"), desktop);
    fs.writeFileSync(path.join(appsDir, "dacx.desktop"), desktop);
  }

  // Icon at root and full hicolor set
  installHicolorIcons(shareRoot, iconFile);
  if (iconFile) {
    fs.copyFileSync(iconFile, path.join(appDir, "dacx.png"));
  } else {
    const hicolor256 = path.join(
      shareRoot,
      "icons",
      "hicolor",
      "256x256",
      "apps",
      "dacx.png",
    );
    if (fs.existsSync(hicolor256)) {
      fs.copyFileSync(hicolor256, path.join(appDir, "dacx.png"));
    }
  }

  // AppRun entry point. Vendored media libs resolve through the binary's
  // $ORIGIN/lib RPATH (set when the portable bundle was staged); the
  // runtime's own GTK/GLib stack must keep resolving to the host, so this
  // launcher deliberately sets no LD_LIBRARY_PATH.
  fs.writeFileSync(
    path.join(appDir, "AppRun"),
    `#!/bin/sh
HERE="$(dirname "$(readlink -f "$0")")"
exec "$HERE/opt/dacx/dacx" "$@"
`,
    { mode: 0o755 },
  );

  const appImageName = "Dacx-Linux-x86_64.AppImage";
  const appImagePath = path.join(releaseDir, appImageName);
  removeIfExists(appImagePath);

  // ARCH must be set for appimagetool. APPIMAGE_EXTRACT_AND_RUN lets the
  // appimagetool AppImage self-extract instead of requiring a mounted FUSE,
  // so the build works on headless/CI hosts without libfuse2 installed.
  run(
    `ARCH=x86_64 APPIMAGE_EXTRACT_AND_RUN=1 "${appimageToolCmd}" "${appDir}" "${appImagePath}"`,
  );

  // Cleanup
  fs.rmSync(appDir, { recursive: true });
  console.log(`  ✓ ${appImageName}`);
}

function buildFlatpak(portableBundle) {
  if (process.platform !== "linux") {
    console.warn(
      "  ⚠ Flatpak bundling requires a Linux host; skipping .flatpak",
    );
    return;
  }

  if (!hasCommand("flatpak-builder") || !hasCommand("flatpak")) {
    console.warn("  ⚠ flatpak/flatpak-builder not found; skipping .flatpak");
    console.warn(
      "    Install: sudo apt-get install -y flatpak flatpak-builder",
    );
    console.warn("    Then re-run: npm run setup:linux");
    return;
  }

  if (!fs.existsSync(path.join(portableBundle, "dacx"))) {
    console.warn(
      `  ⚠ Portable bundle missing at ${portableBundle}; skipping .flatpak`,
    );
    return;
  }

  // Non-fatal: a Flatpak failure must not discard the supported tarball/AppImage
  // already produced in this same run. flatpak-bundle.js prints the exact
  // output path (with the correct arch) on success.
  try {
    run(`node "${path.join(root, "scripts", "flatpak-bundle.js")}"`);
  } catch {
    console.warn(
      "  ⚠ Flatpak bundling failed; skipping .flatpak (other artifacts unaffected).",
    );
  }
}

// ── Helpers ────────────────────────────────────────────────────

function getDirSizeBytes(dirPath) {
  let total = 0;
  for (const entry of fs.readdirSync(dirPath, { withFileTypes: true })) {
    const full = path.join(dirPath, entry.name);
    if (entry.isDirectory()) {
      total += getDirSizeBytes(full);
    } else {
      total += fs.statSync(full).size;
    }
  }
  return total;
}

function findFiles(dirPath, ext) {
  const results = [];
  if (!fs.existsSync(dirPath)) return results;
  for (const entry of fs.readdirSync(dirPath, { withFileTypes: true })) {
    const full = path.join(dirPath, entry.name);
    if (entry.isDirectory()) {
      results.push(...findFiles(full, ext));
    } else if (entry.name.endsWith(ext)) {
      results.push(full);
    }
  }
  return results;
}

// ── Main ───────────────────────────────────────────────────────

console.log(`\nPackaging Dacx v${VERSION} for ${platform}...\n`);

switch (platform) {
  case "win":
    await packageWindows();
    break;
  case "mac":
    packageMac();
    break;
  case "linux":
    await packageLinux();
    break;
  default:
    console.error(`Unknown platform: ${platform}`);
    console.error("Valid options: win, mac, linux");
    process.exit(1);
}

console.log("\nDone. Artifacts in release/\n");
