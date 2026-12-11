#!/usr/bin/env node

const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { githubApi } = require('./github-cli.cjs');
const nativeReleaseProof = require('./native-release-proof.cjs');

const ROOT = path.resolve(__dirname, '..');
const PINNED_TRUST_CONFIG = path.join(ROOT, 'lib', 'services', 'update_trust_config.dart');
const ED25519_SPKI_PREFIX = Buffer.from('302a300506032b6570032100', 'hex');
const PRIMARY_ASSETS = [
  'Dacx-Windows-x64.msi',
  'Dacx-macOS.dmg',
  'Dacx-macOS.zip',
  'Dacx-Linux-x86_64.AppImage',
  'Dacx-Linux-x86_64.flatpak',
  'Dacx-Linux-x86_64.tar.gz',
];
const CHECKSUM_MEMBERSHIP = {
  'SHA256SUMS-Windows-x64.txt': ['Dacx-Windows-x64.msi'],
  'SHA256SUMS-macOS.txt': ['Dacx-macOS.dmg', 'Dacx-macOS.zip'],
  'SHA256SUMS-Linux-x86_64.txt': [
    'Dacx-Linux-x86_64.AppImage',
    'Dacx-Linux-x86_64.flatpak',
    'Dacx-Linux-x86_64.tar.gz',
  ],
};
const CHECKSUM_ASSETS = Object.keys(CHECKSUM_MEMBERSHIP);
const PLATFORM_PROOFS = ['windows', 'macos', 'linux'];
const PACKAGE_PROOF_SCHEMA = 'dacx.e2e.package.v3';
const PLATFORM_PROOF_ASSETS = {
  windows: ['Dacx-Windows-x64.msi'],
  macos: ['Dacx-macOS.dmg', 'Dacx-macOS.zip'],
  linux: CHECKSUM_MEMBERSHIP['SHA256SUMS-Linux-x86_64.txt'],
};

function parseArgs(argv) {
  const args = {
    local: path.join(ROOT, 'release'),
    proofDir: null,
    report: null,
    inspect: false,
    remote: false,
    remoteAssetsFile: null,
    noRemote: false,
    verifySignatures: false,
    allowGpgSkip: false,
    manifestPublicKey: null,
    gpgFingerprint: null,
  };
  for (let index = 0; index < argv.length; index += 1) {
    const item = argv[index];
    if (item === '--inspect') {
      args.inspect = true;
      continue;
    }
    if (item === '--remote') {
      args.remote = true;
      continue;
    }
    if (item === '--no-remote') {
      args.noRemote = true;
      continue;
    }
    if (item === '--verify-signatures') {
      args.verifySignatures = true;
      continue;
    }
    if (item === '--allow-gpg-skip') {
      args.allowGpgSkip = true;
      continue;
    }
    if (!item.startsWith('--')) throw new Error(`Unexpected argument: ${item}`);
    const key = item.slice(2);
    const value = argv[++index];
    if (!value || value.startsWith('--')) throw new Error(`Missing value for ${item}`);
    if (key === 'local') args.local = path.resolve(value);
    else if (key === 'proof-dir') args.proofDir = path.resolve(value);
    else if (key === 'report') args.report = path.resolve(value);
    else if (key === 'remote-assets-file') args.remoteAssetsFile = path.resolve(value);
    else if (key === 'manifest-public-key') args.manifestPublicKey = value;
    else if (key === 'gpg-fingerprint') args.gpgFingerprint = value;
    else throw new Error(`Unknown option: ${item}`);
  }
  return args;
}

function reportPathHint(argv) {
  const index = argv.indexOf('--report');
  if (index >= 0 && argv[index + 1] && !argv[index + 1].startsWith('--')) {
    return path.resolve(argv[index + 1]);
  }
  let version = 'unknown';
  try {
    version = versionFromPackage();
  } catch {
    // Preserve a failure report even when package metadata cannot be read.
  }
  return path.join(ROOT, 'test-results', 'release-proof', version, 'report.json');
}

function versionFromPackage() {
  const pkg = JSON.parse(fs.readFileSync(path.join(ROOT, 'package.json'), 'utf8'));
  if (!/^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$/u.test(pkg.version || '')) {
    throw new Error(`Invalid package.json version: "${pkg.version}"`);
  }
  return pkg.version;
}

function sha256Bytes(bytes) {
  return crypto.createHash('sha256').update(bytes).digest('hex');
}

function sha256(filePath) {
  return sha256Bytes(fs.readFileSync(filePath));
}

function writeJson(filePath, value) {
  fs.mkdirSync(path.dirname(filePath), { recursive: true });
  const temporary = `${filePath}.tmp-${process.pid}`;
  try {
    fs.writeFileSync(temporary, `${JSON.stringify(value, null, 2)}\n`, 'utf8');
    fs.renameSync(temporary, filePath);
  } finally {
    fs.rmSync(temporary, { force: true });
  }
}

function redact(value) {
  return String(value ?? '')
    .replace(/(GPG_PASSPHRASE|DACX_UPDATE_PRIVATE_KEY_PKCS8_BASE64|GITHUB_TOKEN|GH_TOKEN)\s*=\s*[^\s]+/giu, '$1=[REDACTED]')
    .replace(/(authorization\s*:\s*bearer\s+)[^\s]+/giu, '$1[REDACTED]')
    .replace(/\bgh[pousr]_[A-Za-z0-9_]+\b/gu, '[REDACTED_TOKEN]');
}

function allEntries(directory) {
  if (!fs.existsSync(directory)) return [];
  return fs.readdirSync(directory, { withFileTypes: true })
    .map((entry) => entry.name)
    .sort();
}

function verifyAssetSet(localDir) {
  const files = allEntries(localDir);
  const requiredSidecars = [
    ...PRIMARY_ASSETS.map((name) => `${name}.asc`),
    ...CHECKSUM_ASSETS.map((name) => `${name}.asc`),
    'Dacx-update-manifest-Windows-x64.json',
    'Dacx-update-manifest-Windows-x64.json.sig',
  ];
  const required = [...PRIMARY_ASSETS, ...CHECKSUM_ASSETS, ...requiredSidecars];
  const missing = required.filter((name) => !files.includes(name));
  const allowed = new Set(required);
  const unrecognizedArtifacts = files.filter((name) => !allowed.has(name));
  return {
    files,
    required,
    missing,
    unrecognizedArtifacts,
    passed: missing.length === 0 && unrecognizedArtifacts.length === 0,
  };
}

function verifyChecksums(localDir) {
  const entries = [];
  const failures = [];
  const platformMismatches = [];
  const seen = new Set();
  for (const checksumName of CHECKSUM_ASSETS) {
    const filePath = path.join(localDir, checksumName);
    if (!fs.existsSync(filePath)) continue;
    const expectedMembers = new Set(CHECKSUM_MEMBERSHIP[checksumName]);
    for (const line of fs.readFileSync(filePath, 'utf8').split(/\r?\n/u)) {
      if (!line.trim()) continue;
      const match = line.match(/^([a-f0-9]{64})\s+[* ]?(.+)$/iu);
      if (!match) {
        failures.push(`${checksumName}: malformed checksum line`);
        continue;
      }
      const [, expected, rawName] = match;
      const target = path.basename(rawName.trim());
      const targetPath = path.join(localDir, target);
      const entry = {
        checksum: checksumName,
        asset: target,
        expected: expected.toLowerCase(),
        actual: fs.existsSync(targetPath) ? sha256(targetPath) : null,
      };
      entries.push(entry);
      if (rawName.trim() !== target || !path.isAbsolute(targetPath) || target.includes('..')) {
        failures.push(`${checksumName}: unsafe checksum asset path ${rawName.trim()}`);
      }
      if (!expectedMembers.has(target)) {
        platformMismatches.push(`${checksumName}:${target}`);
      }
      if (seen.has(target)) failures.push(`${target}: duplicate checksum entry`);
      seen.add(target);
      if (!entry.actual) failures.push(`${checksumName}: missing asset ${target}`);
      else if (entry.actual !== entry.expected) failures.push(`${checksumName}: hash mismatch for ${target}`);
    }
    for (const member of expectedMembers) {
      const matching = entries.filter((entry) => entry.checksum === checksumName && entry.asset === member);
      if (matching.length !== 1) failures.push(`${checksumName}: expected exactly one entry for ${member}`);
    }
  }
  for (const primary of PRIMARY_ASSETS) {
    if (!seen.has(primary)) failures.push(`missing checksum entry for ${primary}`);
  }
  return {
    entries,
    failures,
    platformMismatches,
    passed: failures.length === 0 && platformMismatches.length === 0,
  };
}

function readPinnedManifestPublicKeys() {
  const source = fs.readFileSync(PINNED_TRUST_CONFIG, 'utf8');
  const block = source.match(/windowsManifestPublicKeysBase64\s*=\s*\[([^\]]*)\]/u);
  const keys = block ? [...block[1].matchAll(/['"]([^'"]+)['"]/gu)].map((m) => m[1].trim()) : [];
  if (!keys.length) throw new Error(`Pinned Windows manifest keys not found in ${PINNED_TRUST_CONFIG}`);
  return keys;
}

function ed25519PublicKey(base64) {
  const raw = Buffer.from(String(base64).trim(), 'base64');
  if (raw.length === 32) {
    return crypto.createPublicKey({ key: Buffer.concat([ED25519_SPKI_PREFIX, raw]), format: 'der', type: 'spki' });
  }
  if (raw.length === 44) {
    return crypto.createPublicKey({ key: raw, format: 'der', type: 'spki' });
  }
  throw new Error('Windows manifest public key must be raw Ed25519 (32 bytes) or SPKI DER');
}

function verifyManifest(localDir, version, explicitPublicKey = null) {
  const manifestPath = path.join(localDir, 'Dacx-update-manifest-Windows-x64.json');
  const signaturePath = `${manifestPath}.sig`;
  const result = { status: 'failed', signature: fs.existsSync(signaturePath), checks: {} };
  if (!fs.existsSync(manifestPath)) {
    result.reason = 'manifest missing';
    return result;
  }
  try {
    const manifestBytes = fs.readFileSync(manifestPath);
    const manifest = JSON.parse(manifestBytes.toString('utf8'));
    const msiPath = path.join(localDir, 'Dacx-Windows-x64.msi');
    const expectedHash = manifest.assets?.['Dacx-Windows-x64.msi'];
    const actualHash = fs.existsSync(msiPath) ? sha256(msiPath) : null;
    const publicKeys = (explicitPublicKey
      ? [explicitPublicKey].flat()
      : readPinnedManifestPublicKeys()).map(ed25519PublicKey);
    let signatureValid = false;
    let signatureError = null;
    try {
      const signatureText = fs.readFileSync(signaturePath, 'utf8').trim();
      if (!/^[A-Za-z0-9+/]+={0,2}$/u.test(signatureText)) throw new Error('signature is not base64');
      const signatureBytes = Buffer.from(signatureText, 'base64');
      if (signatureBytes.length !== 64) throw new Error('signature must contain 64 bytes');
      signatureValid = publicKeys.some((publicKey) => crypto.verify(null, manifestBytes, publicKey, signatureBytes));
    } catch (error) {
      signatureError = error.message;
    }
    result.manifest = manifest;
    result.checks = {
      schema: manifest.schema === 1,
      app: manifest.app === 'Dacx',
      platform: manifest.platform === 'Windows-x64',
      version: manifest.version === version,
      signature: signatureValid,
      msiHash: Boolean(expectedHash && actualHash && String(expectedHash).toLowerCase() === actualHash),
    };
    result.status = Object.values(result.checks).every(Boolean) ? 'passed' : 'failed';
    if (result.status !== 'passed') {
      result.reason = signatureError || (result.checks.signature ? 'manifest checks failed' : 'manifest signature invalid');
    }
  } catch (error) {
    result.reason = `manifest invalid: ${error.message}`;
  }
  return result;
}

function commandExists(command) {
  const lookup = process.platform === 'win32' ? 'where.exe' : 'which';
  return spawnSync(lookup, [command], { stdio: 'ignore', windowsHide: true }).status === 0;
}

function verifyGpg(localDir, expectedFingerprint) {
  const fingerprint = String(expectedFingerprint || '').replace(/\s+/gu, '').toUpperCase();
  if (!/^[A-F0-9]{40,64}$/u.test(fingerprint)) {
    return { status: 'failed', reason: 'GPG fingerprint required (40- or 64-hex)', checks: [], fingerprintMismatches: [] };
  }
  if (!commandExists('gpg')) return { status: 'skipped', reason: 'gpg unavailable', checks: [], fingerprintMismatches: [] };
  const checks = [];
  const fingerprintMismatches = [];
  for (const asset of [...PRIMARY_ASSETS, ...CHECKSUM_ASSETS]) {
    const target = path.join(localDir, asset);
    const signature = `${target}.asc`;
    const result = spawnSync('gpg', ['--batch', '--status-fd', '1', '--verify', signature, target], {
      encoding: 'utf8',
      windowsHide: true,
    });
    const output = redact(`${result.stdout || ''}${result.stderr || ''}`.trim());
    const match = String(result.stdout || '').match(/^\[GNUPG:\] VALIDSIG ([^\r\n]+)$/imu);
    const fields = match?.[1]?.trim().split(/\s+/u) || [];
    const actualFingerprint = fields[0]?.toUpperCase() || null;
    // VALIDSIG's optional final field is the primary-key fingerprint when a
    // signing subkey made the signature. Pin the primary, not an arbitrary subkey.
    const primaryFingerprint = fields[9]?.toUpperCase() || actualFingerprint;
    const fingerprintMatches = primaryFingerprint === fingerprint;
    if (!fingerprintMatches) fingerprintMismatches.push({
      asset, expected: fingerprint, actual: actualFingerprint, primaryFingerprint,
    });
    checks.push({
      asset,
      status: result.status === 0 && Boolean(match) && fingerprintMatches ? 'passed' : 'failed',
      actualFingerprint,
      primaryFingerprint,
      output,
    });
  }
  return {
    status: checks.every((check) => check.status === 'passed') ? 'passed' : 'failed',
    expectedFingerprint: fingerprint,
    checks,
    fingerprintMismatches,
  };
}

function proofPlatform(report) {
  const value = String(report.platform || '').toLowerCase();
  if (value === 'win' || value === 'windows') return 'windows';
  if (value === 'mac' || value === 'macos' || value === 'darwin') return 'macos';
  if (value === 'linux') return 'linux';
  return null;
}

function verifyProofReport(report, platform, expectedArtifact, version, localDir) {
  const failures = [];
  if (report.schema !== PACKAGE_PROOF_SCHEMA) failures.push(`schema must be ${PACKAGE_PROOF_SCHEMA}`);
  if (report.status !== 'passed') failures.push('status must be passed');
  if (report.releaseProof !== true) failures.push('releaseProof must be true');
  if (report.version !== version) failures.push(`version must be ${version}`);
  if (proofPlatform(report) !== platform) failures.push(`platform must be ${platform}`);
  const localArtifact = expectedArtifact ? path.join(localDir, expectedArtifact) : null;
  const localHash = localArtifact && fs.existsSync(localArtifact) ? sha256(localArtifact) : null;
  if (report.artifact?.name !== expectedArtifact) {
    failures.push(`artifact name must be ${expectedArtifact}`);
  }
  if (
    !localHash ||
    !/^[a-f0-9]{64}$/iu.test(String(report.artifact?.sha256 || '')) ||
    String(report.artifact.sha256).toLowerCase() !== localHash
  ) {
    failures.push(`artifact sha256 must match local ${expectedArtifact}`);
  }
  if (report.checks?.artifact?.exists !== true) failures.push('checks.artifact.exists must be true');
  if (report.checks?.hash?.status !== 'passed') failures.push('checks.hash.status must be passed');
  if (report.checks?.checksums?.status !== 'passed') failures.push('checks.checksums.status must be passed');
  if (report.checks?.proofMetadata?.status !== 'passed') failures.push('checks.proofMetadata.status must be passed');
  if (report.checks?.version?.status !== 'passed') failures.push('checks.version.status must be passed');
  if (report.checks?.executableBinding?.status !== 'passed') {
    failures.push('checks.executableBinding.status must be passed');
  }
  if (expectedArtifact.endsWith('.flatpak')) {
    const binding = report.checks?.executableBinding;
    const ref = /^app\/([^/]+)\/[A-Za-z0-9_]+\/[A-Za-z0-9][A-Za-z0-9._-]*$/u.exec(String(binding?.ref || ''));
    if (
      binding?.mode !== 'flatpak-commit' ||
      !/^[a-f0-9]{64}$/u.test(String(binding?.flatpakCommit || '')) ||
      binding?.artifactCommit !== binding?.flatpakCommit ||
      binding?.installedCommit !== binding?.flatpakCommit ||
      !ref || !binding?.appId || ref[1] !== binding.appId ||
      binding?.artifactRef !== binding?.ref
    ) {
      failures.push('Flatpak commit/ref binding must match candidate, metadata and installed payload');
    }
  }
  if (!Array.isArray(report.checks?.requiredPaths) || report.checks.requiredPaths.some((check) => check.status !== 'passed')) {
    failures.push('checks.requiredPaths must be an array containing no failures');
  }
  if (report.checks?.launch?.status !== 'passed') failures.push('checks.launch.status must be passed');
  if (report.checks?.launch?.process?.status !== 'passed') {
    failures.push('checks.launch.process.status must be passed');
  }
  if (report.checks?.launch?.playback?.status !== 'passed') {
    failures.push('checks.launch.playback.status must be passed');
  }
  const playback = report.checks?.launch?.playback;
  if (proofPlatform(playback || {}) !== platform) {
    failures.push(`checks.launch.playback.platform must match target ${platform}`);
  }
  if (playback?.schema !== 'dacx.e2e.desktop-playback.v2') {
    failures.push('checks.launch.playback.schema must be dacx.e2e.desktop-playback.v2');
  }
  if (playback?.releaseProof !== true) failures.push('checks.launch.playback.releaseProof must be true');
  if (playback?.version !== version || playback?.versionMatches !== true) {
    failures.push('checks.launch.playback must match the installed package version');
  }
  if (typeof playback?.runId !== 'string' || !playback.runId.trim()) {
    failures.push('checks.launch.playback.runId must bind the active smoke run');
  }
  if (playback?.fixtureMatch !== true || playback?.subtitleFixtureMatch !== true) {
    failures.push('checks.launch.playback must bind the video and subtitle fixture hashes');
  }
  const nativeLibraries = playback?.nativeLibraries;
  const expectedLibraryPath = nativeReleaseProof.expectedPackagedLibraryPath(
    platform,
    nativeLibraries?.executablePath,
  );
  if (
    nativeLibraries?.status !== 'passed' ||
    !nativeReleaseProof.acceptsPinnedNativeVersions(
      nativeLibraries?.ffmpegVersion,
      nativeLibraries?.mpvVersion,
      platform,
    ) ||
    nativeLibraries?.pathStatus !== 'passed' ||
    !nativeReleaseProof.pathsEqualForPlatform(
      nativeLibraries?.loadedLibraryPath,
      expectedLibraryPath,
      platform,
    ) ||
    !/^[a-f0-9]{64}$/iu.test(String(nativeLibraries?.librarySha256 || '')) ||
    !Number.isSafeInteger(nativeLibraries?.libraryBytes) || nativeLibraries.libraryBytes <= 0
  ) {
    failures.push('checks.launch.playback.nativeLibraries must prove the pinned FFmpeg/mpv and absolute package library path');
  }
  if (platform === 'macos') {
    const slices = Array.isArray(nativeLibraries?.architectures)
      ? [...nativeLibraries.architectures].sort()
      : [];
    if (nativeLibraries?.architectureCheck?.status !== 'passed' ||
        slices.join(',') !== 'arm64,x86_64') {
      failures.push('macOS native library must contain arm64 and x86_64 slices');
    }
  }
  const frame = playback?.videoFrame;
  if (frame?.status !== 'passed' ||
      !/^[a-f0-9]{64}$/iu.test(String(frame?.sha256 || '')) ||
      !Number.isSafeInteger(frame?.bytes) || frame.bytes <= 0 ||
      !Number.isSafeInteger(frame?.width) || frame.width <= 0 ||
      !Number.isSafeInteger(frame?.height) || frame.height <= 0) {
    failures.push('checks.launch.playback.videoFrame must bind a non-empty rendered PNG frame');
  }
  const seek = playback?.seek;
  const durationMs = Number(playback?.durationMs || 0);
  if (seek?.status !== 'passed' || seek.requestedPositionMs !== 1000 ||
      !Number.isFinite(seek.actualPositionMs) || seek.actualPositionMs < 800 ||
      seek.actualPositionMs > 2000 || seek.actualPositionMs >= durationMs) {
    failures.push('checks.launch.playback.seek must prove the requested seek advanced playback');
  }
  const subtitles = playback?.subtitles;
  if (subtitles?.status !== 'passed' || subtitles.active !== true ||
      typeof subtitles.text !== 'string' ||
      !subtitles.text.includes('Dacx release smoke fixture') ||
      subtitles.fixtureMatch !== true) {
    failures.push('checks.launch.playback.subtitles must prove the fixture cue became active');
  }
  if (!Array.isArray(report.checks?.trust) || report.checks.trust.length === 0 || report.checks.trust.some((check) => check.status !== 'passed')) {
    failures.push('checks.trust must contain only passed checks');
  }
  return failures;
}

function verifyProofs(proofDir, version, localDir) {
  const result = { directory: proofDir, reports: [], missing: [], failures: [], passed: false };
  if (!proofDir || !fs.existsSync(proofDir)) {
    result.missing = [...PRIMARY_ASSETS];
    return result;
  }
  const files = fs.readdirSync(proofDir, { withFileTypes: true })
    .filter((entry) => entry.isFile() && entry.name.endsWith('.json') && entry.name !== 'report.json')
    .map((entry) => path.join(proofDir, entry.name));
  const found = new Set();
  for (const filePath of files) {
    let report;
    try {
      report = JSON.parse(fs.readFileSync(filePath, 'utf8'));
    } catch (error) {
      result.failures.push(`${path.basename(filePath)}: invalid JSON (${error.message})`);
      continue;
    }
    // Playback receipts may share this directory and carry a platform, but are
    // not package proof reports. Discover package proof by schema/artifact, not OS.
    if (/^dacx\.e2e\.(?:desktop-)?playback\./u.test(String(report.schema || ''))) continue;
    const artifact = report.artifact?.name;
    const platform = PLATFORM_PROOFS.find((candidate) => PLATFORM_PROOF_ASSETS[candidate].includes(artifact));
    const packageReport = String(report.schema || '').startsWith('dacx.e2e.package.') ||
      platform || PLATFORM_PROOFS.includes(path.basename(filePath, '.json').toLowerCase());
    if (!packageReport) continue;
    if (!platform) {
      result.failures.push(`${path.basename(filePath)}: unrecognized package proof artifact ${artifact || '(missing)'}`);
      continue;
    }
    found.add(artifact);
    const failures = verifyProofReport(report, platform, artifact, version, localDir);
    result.reports.push({ file: filePath, platform, artifact, version: report.version, status: report.status, releaseProof: report.releaseProof, failures });
    result.failures.push(...failures.map((failure) => `${path.basename(filePath)}: ${failure}`));
  }
  result.missing = PRIMARY_ASSETS.filter((artifact) => !found.has(artifact));
  result.passed = result.missing.length === 0 && result.failures.length === 0;
  return result;
}

function remoteAssetsFromFile(filePath) {
  const parsed = JSON.parse(fs.readFileSync(filePath, 'utf8'));
  if (Array.isArray(parsed)) return parsed;
  if (Array.isArray(parsed.assets)) return parsed.assets;
  throw new Error('remote assets file must contain an array or { assets: [] }');
}

async function downloadRemoteBytes(url) {
  const response = await fetch(url, { redirect: 'follow', signal: AbortSignal.timeout(60_000) });
  if (!response.ok) throw new Error(`download returned HTTP ${response.status}`);
  const bytes = Buffer.from(await response.arrayBuffer());
  const temporary = path.join(os.tmpdir(), `dacx-release-verify-${process.pid}-${Date.now()}.bin`);
  try {
    fs.writeFileSync(temporary, bytes);
    return { size: fs.statSync(temporary).size, digest: sha256(temporary) };
  } finally {
    fs.rmSync(temporary, { force: true });
  }
}

async function verifyRemoteAssets(version, expectedNames, localDir, options, log) {
  let assets;
  let release = null;
  if (options.remoteAssetsFile) {
    assets = remoteAssetsFromFile(options.remoteAssetsFile);
  } else {
    const owner = process.env.GH_REPO_OWNER || 'BurntToasters';
    const name = process.env.GH_REPO_NAME || 'Dacx';
    const releases = githubApi('GET', `/repos/${owner}/${name}/releases?per_page=100`);
    release = Array.isArray(releases) ? releases.find((item) => item.tag_name === `v${version}`) : null;
    if (!release) return { status: 'failed', reason: `draft v${version} not found` };
    if (!release.draft) return { status: 'failed', reason: `release v${version} is already published` };
    assets = release.assets || [];
  }
  const actualNames = assets.map((asset) => asset.name).sort();
  const expected = [...expectedNames].sort();
  const missing = expected.filter((asset) => !actualNames.includes(asset));
  const unexpected = actualNames.filter((asset) => !expected.includes(asset));
  const digestMismatches = [];
  const sizeMismatches = [];
  const downloadFailures = [];
  for (const name of expectedNames) {
    const remote = assets.find((asset) => asset.name === name);
    const localPath = path.join(localDir, name);
    if (!remote || !fs.existsSync(localPath)) continue;
    const localSize = fs.statSync(localPath).size;
    const localDigest = sha256(localPath);
    if (typeof remote.size !== 'number' || remote.size !== localSize) sizeMismatches.push(name);
    const advertised = typeof remote.digest === 'string' ? remote.digest.split(':').pop().toLowerCase() : null;
    if (advertised) {
      if (!/^[a-f0-9]{64}$/u.test(advertised) || advertised !== localDigest) digestMismatches.push(name);
      continue;
    }
    if (!remote.browser_download_url) {
      downloadFailures.push(`${name}: no GitHub digest or download URL`);
      continue;
    }
    try {
      const downloaded = await downloadRemoteBytes(remote.browser_download_url);
      if (downloaded.size !== localSize) sizeMismatches.push(name);
      if (downloaded.digest !== localDigest) digestMismatches.push(name);
    } catch (error) {
      downloadFailures.push(`${name}: ${error.message}`);
      log.push(`${name}: ${error.message}`);
    }
  }
  return {
    status: missing.length === 0 && unexpected.length === 0 && digestMismatches.length === 0 && sizeMismatches.length === 0 && downloadFailures.length === 0 ? 'passed' : 'failed',
    tag: release?.tag_name || `v${version}`,
    draft: release?.draft ?? true,
    assets: actualNames,
    missing,
    unexpected,
    digestMismatches,
    sizeMismatches,
    downloadFailures,
  };
}

function createReport(version = null, local = null) {
  return {
    schema: 'dacx.release-proof.v1',
    version,
    tag: version ? `v${version}` : null,
    status: 'failed',
    releaseProof: false,
    mode: 'inspection',
    publicationBlockers: [],
    local: { directory: local },
    primaryAssets: null,
    checksums: null,
    manifest: null,
    signatures: null,
    platformProof: null,
    remote: null,
    error: null,
    log: '',
  };
}

async function run(argv = process.argv.slice(2)) {
  const reportPath = reportPathHint(argv);
  let report = createReport();
  const log = [];
  try {
    const args = parseArgs(argv);
    const publicationRequested = !args.inspect && (args.remote || args.verifySignatures);
    const version = versionFromPackage();
    const proofDir = args.proofDir || path.join(ROOT, 'test-results', 'release-proof', version);
    const expectedNames = [
      ...PRIMARY_ASSETS,
      ...CHECKSUM_ASSETS,
      ...PRIMARY_ASSETS.map((name) => `${name}.asc`),
      ...CHECKSUM_ASSETS.map((name) => `${name}.asc`),
      'Dacx-update-manifest-Windows-x64.json',
      'Dacx-update-manifest-Windows-x64.json.sig',
    ];
    report = createReport(version, args.local);
    report.primaryAssets = verifyAssetSet(args.local);
    log.push(`Assets: ${report.primaryAssets.files.join(', ')}`);
    report.checksums = verifyChecksums(args.local);
    report.manifest = verifyManifest(args.local, version, args.manifestPublicKey);
    const pinnedManifest = args.manifestPublicKey ? verifyManifest(args.local, version) : report.manifest;
    report.manifest.pinnedStatus = pinnedManifest.status;
    const configuredFingerprint = process.env.GPG_FINGERPRINT || process.env.RELEASE_GPG_FINGERPRINT;
    const expectedFingerprint = args.gpgFingerprint || configuredFingerprint;
    report.signatures = args.verifySignatures
      ? verifyGpg(args.local, expectedFingerprint)
      : { status: 'not-requested', expectedFingerprint: expectedFingerprint || null };
    if (args.verifySignatures && report.signatures.status === 'skipped' && !args.allowGpgSkip) report.signatures.status = 'failed';
    report.platformProof = verifyProofs(proofDir, version, args.local);
    if (args.remote && !args.noRemote) {
      report.remote = await verifyRemoteAssets(version, expectedNames, args.local, args, log);
    } else {
      report.remote = { status: 'not-requested' };
    }
    const signaturePass = report.signatures.status === 'passed' || report.signatures.status === 'not-requested' || (report.signatures.status === 'skipped' && args.allowGpgSkip);
    const inspectionPass = [
      report.primaryAssets.passed,
      report.checksums.passed,
      report.manifest.status === 'passed',
      signaturePass,
      report.platformProof.passed,
      report.remote.status === 'passed' || report.remote.status === 'not-requested',
    ].every(Boolean);
    if (!inspectionPass) report.publicationBlockers.push('inspection checks must pass');
    if (report.signatures.status !== 'passed') report.publicationBlockers.push('GPG verification must pass');
    if (report.remote.status !== 'passed' || !args.remote || args.noRemote || args.remoteAssetsFile) {
      report.publicationBlockers.push('live GitHub draft verification must pass');
    }
    if (pinnedManifest.status !== 'passed') {
      report.publicationBlockers.push('manifest must verify against repository-pinned keys');
    }
    if (args.inspect) report.publicationBlockers.push('explicit inspection mode cannot establish publication proof');
    report.releaseProof = inspectionPass && report.publicationBlockers.length === 0;
    report.mode = publicationRequested ? 'publication' : 'inspection';
    report.status = inspectionPass && (!publicationRequested || report.releaseProof) ? 'passed' : 'failed';
    log.push(`Status: ${report.status}`);
  } catch (error) {
    report.error = redact(error.message || String(error));
    log.push(`ERROR: ${report.error}`);
  }
  report.log = redact(log.join('\n'));
  writeJson(reportPath, report);
  fs.writeFileSync(`${reportPath}.log`, `${redact(log.join('\n'))}\n`, 'utf8');
  return report.status === 'passed' ? 0 : 1;
}

if (require.main === module) {
  run()
    .then((code) => {
      process.exitCode = code;
    })
    .catch((error) => {
      console.error(error.message || String(error));
      process.exitCode = 1;
    });
}

module.exports = {
  PRIMARY_ASSETS,
  PLATFORM_PROOF_ASSETS,
  CHECKSUM_ASSETS,
  verifyAssetSet,
  verifyChecksums,
  verifyManifest,
  readPinnedManifestPublicKeys,
  verifyProofs,
  verifyRemoteAssets,
  run,
};
