// WIN: Requires Flutter and VS C++
// MAC: Requires Homebrew
// Linux: Requires Deb/Ubuntu-based

import { execSync } from 'node:child_process';
import { existsSync } from 'node:fs';
import { platform } from 'node:os';
import { sevenZipExecutable, sevenZipInstallHint } from './get-libmpv.js';

const target = process.argv[2];
if (!['win', 'mac', 'linux'].includes(target)) {
  console.error('Usage: node scripts/setup.js <win|mac|linux>');
  process.exit(1);
}

function run(cmd, opts = {}) {
  console.log(`\n▶ ${cmd}`);
  try {
    execSync(cmd, { stdio: 'inherit', shell: true, ...opts });
    return true;
  } catch {
    if (!opts.allowFail) {
      console.error(`✖ Command failed: ${cmd}`);
      process.exit(1);
    }
    return false;
  }
}

function hasCmd(name) {
  try {
    const check = platform() === 'win32'
      ? `where ${name} 2>nul`
      : `command -v ${name}`;
    execSync(check, { stdio: 'ignore', shell: true });
    return true;
  } catch {
    return false;
  }
}

function canRun(cmd) {
  try {
    execSync(cmd, { stdio: 'ignore', shell: true });
    return true;
  } catch {
    return false;
  }
}

function hasSevenZip() {
  try {
    sevenZipExecutable();
    return true;
  } catch {
    return false;
  }
}

// get:libmpv extracts the pinned .7z archives, so a fresh builder needs 7-Zip.
function ensureSevenZip(installCommand) {
  if (hasSevenZip()) {
    console.log('✔ 7-Zip found');
    return;
  }
  console.log('\nInstalling 7-Zip (required by npm run get:libmpv)...');
  run(installCommand, { allowFail: true });
  if (!hasSevenZip()) {
    console.error(`\n✖ 7-Zip is required but could not be installed.\n  Install it with: ${sevenZipInstallHint()}`);
    process.exit(1);
  }
  console.log('✔ 7-Zip installed');
}

function header(msg) {
  console.log(`\n${'─'.repeat(60)}\n  ${msg}\n${'─'.repeat(60)}`);
}

function hasBootstrapDart() {
  return hasCmd('dart');
}

function ensureDartOrFlutterForFvm() {
  if (hasBootstrapDart()) return true;
  return resolveFlutterOnWindowsPath();
}

function resolveFlutterOnWindowsPath() {
  if (platform() !== 'win32') return hasCmd('flutter');
  if (hasCmd('flutter')) return true;

  const userProfile = process.env.USERPROFILE;
  const localAppData = process.env.LOCALAPPDATA;
  const candidates = [
    'C:\\src\\flutter\\bin',
    userProfile ? `${userProfile}\\flutter\\bin` : null,
    userProfile ? `${userProfile}\\dev\\flutter\\bin` : null,
    localAppData ? `${localAppData}\\Programs\\flutter\\bin` : null,
  ].filter(Boolean);

  for (const candidate of candidates) {
    if (!existsSync(candidate)) continue;
    process.env.PATH = `${candidate};${process.env.PATH ?? ''}`;
    if (hasCmd('flutter')) return true;
  }

  return false;
}

function printWindowsFlutterInstallHelp() {
  console.error(
    '\n✖ Dart or Flutter is not available on PATH (needed to bootstrap FVM).\n' +
    '  Install Flutter manually on Windows, restart terminal, then re-run setup.\n' +
    '  Docs: https://docs.flutter.dev/install/manual\n\n' +
    '  Quick PowerShell option:\n' +
    '  git clone https://github.com/flutter/flutter.git -b stable C:\\src\\flutter\n' +
    '  [Environment]::SetEnvironmentVariable("Path", $env:Path + ";C:\\src\\flutter\\bin", "User")\n\n' +
    '  Verify in a new terminal:\n' +
    '  flutter --version\n'
  );
}

function hasMacXcodebuild() {
  return (
    canRun('xcrun --find xcodebuild') &&
    canRun('xcodebuild -version')
  );
}

function printMacXcodeInstallHelp() {
  console.error(
    '\n✖ Full Xcode is required for macOS builds, but xcodebuild is unavailable.\n' +
    '  Install Xcode from the App Store or https://developer.apple.com/xcode/\n' +
    '  Then run:\n' +
    '  sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer\n' +
    '  sudo xcodebuild -runFirstLaunch\n' +
    '  sudo xcodebuild -license accept\n\n' +
    '  Verify:\n' +
    '  xcrun --find xcodebuild\n' +
    '  xcodebuild -version\n'
  );
}

// Win

function setupWindows() {
  header('Dacx: Windows setup');

  // Dart (for FVM) or a Flutter SDK on PATH — setup:flutter pins .fvmrc afterward.
  if (!ensureDartOrFlutterForFvm()) {
    printWindowsFlutterInstallHelp();
    process.exit(1);
  }
  console.log('✔ Dart or Flutter found (FVM bootstrap)');

  // Visual Studio Build Tools check
  console.log('\n⚠  Windows desktop builds require Visual Studio Build Tools with the');
  console.log('   "Desktop development with C++" workload. If not installed:');
  console.log('   winget install Microsoft.VisualStudio.2022.BuildTools');
  console.log('   Then add the C++ desktop workload via the VS Installer.');
  console.log('   For the release MSI installer, install WiX v7 (.NET global tool):');
  console.log('     dotnet tool install -g wix --version 7.0.0');
  console.log('     wix eula accept wix7');
  console.log('   (WiX v3 candle/light is no longer supported.)');

  ensureSevenZip('winget install --id 7zip.7zip -e --accept-source-agreements --accept-package-agreements');

  // Common steps
  commonSetup();

  header('Windows setup complete');
  console.log('Run "fvm flutter doctor" to verify everything is configured.');
  console.log('Run "npm run dev:win" to start the app.\n');
}

// macOS

function setupMac() {
  header('Dacx: macOS setup');

  // Xcode CLI tools
  console.log('\nChecking Xcode command-line tools...');
  run('xcode-select --install 2>/dev/null || true', { allowFail: true });
  run('sudo xcodebuild -license accept 2>/dev/null || true', { allowFail: true });

  // Full Xcode (required for flutter build macos / release:mac)
  if (!hasMacXcodebuild()) {
    const xcodeDeveloperDir = '/Applications/Xcode.app/Contents/Developer';
    if (existsSync(`${xcodeDeveloperDir}/usr/bin/xcodebuild`)) {
      console.log('\nXcode.app detected. Attempting to switch active developer directory...');
      run(`sudo xcode-select --switch "${xcodeDeveloperDir}"`, { allowFail: true });
      run('sudo xcodebuild -runFirstLaunch', { allowFail: true });
      run('sudo xcodebuild -license accept', { allowFail: true });
    }
  }
  if (!hasMacXcodebuild()) {
    printMacXcodeInstallHelp();
    process.exit(1);
  }
  console.log('✔ Xcode found');

  // Homebrew
  if (!hasCmd('brew')) {
    console.error(
      '\n✖ Homebrew is required but not installed.\n' +
      '  Install it from https://brew.sh then re-run this script.'
    );
    process.exit(1);
  } else {
    console.log('✔ Homebrew found');
  }

  // Flutter (or Dart alone) — FVM pins the project SDK in commonSetup.
  if (!hasCmd('flutter') && !hasBootstrapDart()) {
    console.log('\nInstalling Flutter via Homebrew...');
    run('brew install --cask flutter');
    console.log('\n⚠  You may need to restart your terminal / re-open SSH session so flutter is on PATH.');
  } else {
    console.log('✔ Dart or Flutter found (FVM bootstrap)');
  }

  // CocoaPods
  if (!hasCmd('pod')) {
    console.log('\nInstalling CocoaPods...');
    run('brew install cocoapods');
  } else {
    console.log('✔ CocoaPods found');
  }

  ensureSevenZip('brew install sevenzip');

  // Common steps
  commonSetup();

  header('macOS setup complete');
  console.log('Run "fvm flutter doctor" to verify everything is configured.');
  console.log('Run "npm run dev:mac" to start the app.\n');
}

// Linux

function setupLinux() {
  header('Dacx: Linux setup (apt-based)');

  // System packages for Flutter desktop, pinned libmpv extraction, and packaging.
  const packages = [
    'clang', 'cmake', 'ninja-build', 'pkg-config',
    'libgtk-3-dev', 'libx11-dev', 'libxi-dev', 'libepoxy-dev',
    'libunwind-dev',
    'patchelf',
    'curl', 'git', 'unzip', 'xz-utils', 'zip', '7zip',
    'flatpak', 'flatpak-builder',
  ];

  console.log('\nInstalling system packages...');
  run(`sudo apt-get update`);
  run(`sudo apt-get install -y ${packages.join(' ')}`);

  // Flutter via snap (or existing Dart) — FVM pins the project SDK in commonSetup.
  if (!hasCmd('flutter') && !hasBootstrapDart()) {
    console.log('\nInstalling Flutter via snap...');
    if (hasCmd('snap')) {
      run('sudo snap install flutter --classic');
    } else {
      console.log('snap not available. Trying manual install...');
      run('sudo apt-get install -y snapd', { allowFail: true });
      if (hasCmd('snap')) {
        run('sudo snap install flutter --classic');
      } else {
        console.error(
          '\n✖ Could not install Flutter automatically.\n' +
          '  Install manually: https://docs.flutter.dev/get-started/install/linux/desktop\n' +
          '  Then re-run this script.'
        );
        process.exit(1);
      }
    }
    console.log('\n⚠  You may need to restart your terminal / re-open SSH session so flutter is on PATH.');
  } else {
    console.log('✔ Flutter found');
  }

  commonSetup();

  // ── appimagetool ──────────────────────────────────────────────
  header('appimagetool (.AppImage builds)');
  let machineArch = 'x86_64';
  try {
    machineArch = execSync('uname -m', { encoding: 'utf8' }).trim();
  } catch {
    // uname unavailable; default to x86_64
  }
  const appimageArch = machineArch === 'aarch64' ? 'aarch64' : 'x86_64';
  const appimageUrl = `https://github.com/AppImage/appimagetool/releases/latest/download/appimagetool-${appimageArch}.AppImage`;
  const allowUnverifiedInstall = process.env.DACX_ALLOW_UNVERIFIED_APPIMAGETOOL === '1';
  if (allowUnverifiedInstall) {
    const tmpPath = '/tmp/appimagetool-download';
    const appimageInstalled =
      run(`curl -fL --progress-bar -o "${tmpPath}" "${appimageUrl}"`, { allowFail: true }) &&
      run(`chmod +x "${tmpPath}"`, { allowFail: true }) &&
      run(`sudo mv -f "${tmpPath}" /usr/local/bin/appimagetool`, { allowFail: true });
    if (appimageInstalled) {
      console.log('✔ appimagetool installed → /usr/local/bin/appimagetool');
    } else {
      console.warn('⚠ appimagetool install failed; .AppImage builds will be skipped.');
      console.warn('  Install manually from a trusted release asset and verify checksum/signature first.');
    }
  } else {
    console.warn('⚠ Skipping automatic appimagetool install by default (security hardening).');
    console.warn('  Install manually with signature/checksum verification:');
    console.warn(`  ${appimageUrl}`);
    console.warn('  To force the previous behavior, set DACX_ALLOW_UNVERIFIED_APPIMAGETOOL=1.');
  }

  // ── Flatpak build runtime ─────────────────────────────────────
  header('Setting up Flatpak build runtime (Freedesktop 25.08)');
  run(
    'sudo flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo',
    { allowFail: true },
  );
  const flatpakRuntimeInstalled = run(
    'sudo flatpak install -y --noninteractive flathub org.freedesktop.Platform//25.08 org.freedesktop.Sdk//25.08',
    { allowFail: true },
  );
  if (flatpakRuntimeInstalled) {
    console.log('✔ Freedesktop Platform/SDK 25.08 ready');
  } else {
    console.warn('⚠ Flatpak runtime install failed; flatpak:bundle builds will be skipped.');
    console.warn('  Run manually: sudo flatpak install flathub org.freedesktop.Platform//25.08 org.freedesktop.Sdk//25.08');
  }

  header('Linux setup complete');
  console.log('Run "fvm flutter doctor" to verify everything is configured.');
  console.log('Run "npm run dev:linux" to start the app.\n');
}

// all platforms

function commonSetup() {
  header('Common setup');

  console.log('\nInstalling npm packages...');
  run('npm install');

  console.log('\nPinning Flutter via FVM (.fvmrc)...');
  run('npm run setup:flutter');

  const desktopDevice = target === 'win' ? 'windows' : target === 'mac' ? 'macos' : 'linux';
  run(`fvm flutter config --enable-${desktopDevice}-desktop`, { allowFail: true });

  run('fvm flutter doctor -v', { allowFail: true });
}

switch (target) {
  case 'win':   setupWindows(); break;
  case 'mac':   setupMac();     break;
  case 'linux': setupLinux();   break;
}
