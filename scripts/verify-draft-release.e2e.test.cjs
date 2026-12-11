const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const crypto = require('node:crypto');
const { spawnSync } = require('node:child_process');
const test = require('node:test');

const root = path.dirname(path.dirname(__filename));
const script = path.join(root, 'scripts', 'verify-draft-release.cjs');
const version = JSON.parse(fs.readFileSync(path.join(root, 'package.json'), 'utf8')).version;
const primary = [
  'Dacx-Windows-x64.msi',
  'Dacx-macOS.dmg',
  'Dacx-macOS.zip',
  'Dacx-Linux-x86_64.AppImage',
  'Dacx-Linux-x86_64.flatpak',
  'Dacx-Linux-x86_64.tar.gz',
];
const signable = primary;
const checksums = [
  'SHA256SUMS-Windows-x64.txt',
  'SHA256SUMS-macOS.txt',
  'SHA256SUMS-Linux-x86_64.txt',
];
const proofAssets = {
  windows: 'Dacx-Windows-x64.msi',
  macos: 'Dacx-macOS.dmg',
  'macos-zip': 'Dacx-macOS.zip',
  linux: 'Dacx-Linux-x86_64.AppImage',
  'linux-flatpak': 'Dacx-Linux-x86_64.flatpak',
  'linux-tar': 'Dacx-Linux-x86_64.tar.gz',
};
const HAS_GPG = spawnSync('gpg', ['--version'], { stdio: 'ignore' }).status === 0;

function run(args, env = {}, executable = script) {
  return spawnSync(process.execPath, [executable, ...args], {
    cwd: root,
    encoding: 'utf8',
    windowsHide: true,
    env: { ...process.env, ...env },
  });
}

function sha256(file) {
  return require('node:crypto').createHash('sha256').update(fs.readFileSync(file)).digest('hex');
}

function fixtureRoot() {
  return fs.mkdtempSync(path.join(os.tmpdir(), 'dacx-release-verifier-'));
}

function createFixture(base) {
  const release = path.join(base, 'release');
  const proof = path.join(base, 'proof');
  fs.mkdirSync(release, { recursive: true });
  fs.mkdirSync(proof, { recursive: true });
  for (const name of primary) fs.writeFileSync(path.join(release, name), `fixture:${name}`);
  const groups = {
    'SHA256SUMS-Windows-x64.txt': ['Dacx-Windows-x64.msi'],
    'SHA256SUMS-macOS.txt': ['Dacx-macOS.dmg', 'Dacx-macOS.zip'],
    'SHA256SUMS-Linux-x86_64.txt': primary.slice(3),
  };
  for (const [name, entries] of Object.entries(groups)) {
    fs.writeFileSync(
      path.join(release, name),
      entries.map((entry) => `${sha256(path.join(release, entry))}  ${entry}`).join('\n') + '\n',
    );
  }
  for (const name of signable) fs.writeFileSync(path.join(release, `${name}.asc`), 'test signature\n');
  for (const name of checksums) fs.writeFileSync(path.join(release, `${name}.asc`), 'test signature\n');
  const manifest = JSON.stringify({
      schema: 1,
      app: 'Dacx',
      platform: 'Windows-x64',
      version,
      assets: { 'Dacx-Windows-x64.msi': sha256(path.join(release, 'Dacx-Windows-x64.msi')) },
    }, null, 2) + '\n';
  fs.writeFileSync(path.join(release, 'Dacx-update-manifest-Windows-x64.json'), manifest);
  const keyPair = crypto.generateKeyPairSync('ed25519');
  const publicDer = keyPair.publicKey.export({ format: 'der', type: 'spki' });
  fs.writeFileSync(
    path.join(release, 'Dacx-update-manifest-Windows-x64.json.sig'),
    `${crypto.sign(null, Buffer.from(manifest), keyPair.privateKey).toString('base64')}\n`,
  );
  for (const [name, proofAsset] of Object.entries(proofAssets)) {
    const platform = name.split('-')[0];
    fs.writeFileSync(
      path.join(proof, `${name}.json`),
      JSON.stringify({
        schema: 'dacx.e2e.package.v3',
        status: 'passed',
        releaseProof: true,
        synthetic: true,
        version,
        platform,
        artifact: {
          name: proofAsset,
          sha256: sha256(path.join(release, proofAsset)),
        },
        checks: {
          artifact: { exists: true },
          hash: { status: 'passed' },
          checksums: { status: 'passed' },
          proofMetadata: { status: 'passed' },
          version: { status: 'passed', expected: version },
          executableBinding: proofAsset.endsWith('.flatpak') ? {
            status: 'passed',
            mode: 'flatpak-commit',
            flatpakCommit: 'a'.repeat(64),
            artifactCommit: 'a'.repeat(64),
            installedCommit: 'a'.repeat(64),
            ref: 'app/run.rosie.dacx/x86_64/stable',
            artifactRef: 'app/run.rosie.dacx/x86_64/stable',
            appId: 'run.rosie.dacx',
          } : { status: 'passed' },
          requiredPaths: [],
          launch: {
            status: 'passed',
            process: { status: 'passed' },
            playback: {
              schema: 'dacx.e2e.desktop-playback.v2',
              status: 'passed',
              releaseProof: true,
              version,
              versionMatches: true,
              fixtureMatch: true,
              subtitleFixtureMatch: true,
              durationMs: 6000,
              runId: `fixture-${name}`,
              platform,
              nativeLibraries: {
                status: 'passed',
                ffmpegVersion: 'n9.0.2',
                mpvVersion: 'mpv v0.42.0',
                executablePath: {
                  windows: 'C:\\Dacx\\dacx.exe',
                  macos: '/Dacx.app/Contents/MacOS/dacx',
                  linux: '/Dacx/dacx',
                }[platform],
                loadedLibraryPath: {
                  windows: 'C:\\Dacx\\libmpv-2.dll',
                  macos: '/Dacx.app/Contents/Frameworks/Mpv.framework/Mpv',
                  linux: '/Dacx/lib/libmpv.so.2',
                }[platform],
                librarySha256: 'a'.repeat(64),
                libraryBytes: 4096,
                pathStatus: 'passed',
                architectures: platform === 'macos' ? ['arm64', 'x86_64'] : undefined,
                architectureCheck: platform === 'macos' ? { status: 'passed' } : undefined,
              },
              videoFrame: {
                status: 'passed', sha256: 'b'.repeat(64), bytes: 1024, width: 64, height: 48,
              },
              seek: { status: 'passed', requestedPositionMs: 1000, actualPositionMs: 1000 },
              subtitles: {
                status: 'passed', active: true, text: 'Dacx release smoke fixture',
                fixtureMatch: true,
              },
            },
          },
          trust: [{ status: 'passed' }],
        },
      }) + '\n',
    );
  }
  const remoteAssetsPath = path.join(base, 'remote-assets.json');
  fs.writeFileSync(
    remoteAssetsPath,
    JSON.stringify(
      [...fs.readdirSync(release)].map((name) => ({
        name,
        size: fs.statSync(path.join(release, name)).size,
        digest: `sha256:${sha256(path.join(release, name))}`,
      })),
      null,
      2,
    ) + '\n',
  );
  return {
    release,
    proof,
    remoteAssetsPath,
    manifestPublicKey: publicDer.subarray(publicDer.length - 32).toString('base64'),
  };
}

test('draft verifier audits complete local release and emits repeatable report', () => {
  const base = fixtureRoot();
  const { release, proof, remoteAssetsPath, manifestPublicKey } = createFixture(base);
  const report = path.join(base, 'report.json');
  const result = run([
    '--local', release,
    '--proof-dir', proof,
    '--report', report,
    '--allow-gpg-skip',
    '--inspect',
    '--remote',
    '--remote-assets-file', remoteAssetsPath,
    '--manifest-public-key', manifestPublicKey,
  ]);
  assert.equal(result.status, 0, result.stderr || result.stdout);
  const parsed = JSON.parse(fs.readFileSync(report, 'utf8'));
  assert.equal(parsed.status, 'passed');
  assert.equal(parsed.releaseProof, false, 'offline fixtures and alternate keys are inspection only');
  assert.equal(parsed.mode, 'inspection');
  assert.deepEqual(parsed.primaryAssets.missing, []);
  assert.deepEqual(parsed.platformProof.missing, []);
  assert.match(parsed.log, /Dacx-Windows-x64\.msi/);
});

test('draft verifier accepts the current package proof v3 schema', () => {
  const base = fixtureRoot();
  const { release, proof, manifestPublicKey } = createFixture(base);
  const report = path.join(base, 'report.json');
  const result = run([
    '--local', release,
    '--proof-dir', proof,
    '--report', report,
    '--allow-gpg-skip',
    '--no-remote',
    '--manifest-public-key', manifestPublicKey,
  ]);
  assert.equal(result.status, 0, result.stderr || result.stdout);
  assert.equal(JSON.parse(fs.readFileSync(report, 'utf8')).releaseProof, false);
});

test('1.1.0 retirement rejects stale DEB/RPM assets and proofs with repeatable evidence', (t) => {
  const evidencePath = path.join(
    root,
    'test-results',
    'e2e',
    'release-retirement',
    `deb-rpm-retirement-${version}.json`,
  );
  const evidence = {
    schema: 'dacx.release-retirement.e2e.v1',
    version,
    status: 'running',
    cases: [],
  };
  fs.mkdirSync(path.dirname(evidencePath), { recursive: true });
  const writeEvidence = () => fs.writeFileSync(evidencePath, `${JSON.stringify(evidence, null, 2)}\n`);
  writeEvidence();

  function verify(fixture, { remote = false } = {}) {
    const reportPath = path.join(path.dirname(fixture.remoteAssetsPath), 'retirement-report.json');
    const args = [
      '--local', fixture.release,
      '--proof-dir', fixture.proof,
      '--report', reportPath,
      '--manifest-public-key', fixture.manifestPublicKey,
      '--inspect',
    ];
    if (remote) args.push('--remote', '--remote-assets-file', fixture.remoteAssetsPath);
    const result = run(args);
    return { result, report: JSON.parse(fs.readFileSync(reportPath, 'utf8')) };
  }

  const validFixture = createFixture(fixtureRoot());
  const valid = verify(validFixture, { remote: true });
  assert.equal(valid.result.status, 0, valid.result.stderr || valid.result.stdout);
  assert.equal(
    valid.report.primaryAssets.required.filter((name) => primary.includes(name)).length,
    6,
  );
  assert.deepEqual(valid.report.remote.unexpected, []);
  evidence.cases.push({ name: 'six-supported-artifacts-pass', status: 'passed' });
  writeEvidence();

  const staleRemoteFixture = createFixture(fixtureRoot());
  const remoteAssets = JSON.parse(fs.readFileSync(staleRemoteFixture.remoteAssetsPath, 'utf8'));
  for (const name of ['Dacx-Linux-amd64.deb', 'Dacx-Linux-x86_64.rpm']) {
    remoteAssets.push({ name, size: 1, digest: `sha256:${'0'.repeat(64)}` });
  }
  fs.writeFileSync(staleRemoteFixture.remoteAssetsPath, `${JSON.stringify(remoteAssets, null, 2)}\n`);
  const staleRemote = verify(staleRemoteFixture, { remote: true });
  assert.notEqual(staleRemote.result.status, 0, 'remote DEB/RPM assets must fail verification');
  assert.deepEqual(staleRemote.report.remote.unexpected.sort(), [
    'Dacx-Linux-amd64.deb',
    'Dacx-Linux-x86_64.rpm',
  ]);
  evidence.cases.push({
    name: 'remote-retired-formats-rejected',
    status: 'passed',
    unexpected: staleRemote.report.remote.unexpected,
  });
  writeEvidence();

  const staleLocalFixture = createFixture(fixtureRoot());
  for (const name of ['Dacx-Linux-amd64.deb', 'Dacx-Linux-x86_64.rpm']) {
    fs.writeFileSync(path.join(staleLocalFixture.release, name), 'retired artifact');
  }
  const staleLocal = verify(staleLocalFixture);
  assert.notEqual(staleLocal.result.status, 0, 'stale local DEB/RPM files must fail verification');
  assert.ok(staleLocal.report.primaryAssets.unrecognizedArtifacts.includes('Dacx-Linux-amd64.deb'));
  assert.ok(staleLocal.report.primaryAssets.unrecognizedArtifacts.includes('Dacx-Linux-x86_64.rpm'));
  evidence.cases.push({
    name: 'local-retired-formats-rejected',
    status: 'passed',
    unrecognized: staleLocal.report.primaryAssets.unrecognizedArtifacts,
  });
  writeEvidence();

  const legacyProofFixture = createFixture(fixtureRoot());
  fs.writeFileSync(path.join(legacyProofFixture.proof, 'linux-deb.json'), JSON.stringify({
    schema: 'dacx.e2e.package.v2',
    status: 'passed',
    releaseProof: true,
    version,
    platform: 'linux',
    artifact: { name: 'Dacx-Linux-amd64.deb', sha256: 'a'.repeat(64) },
  }));
  const legacyProof = verify(legacyProofFixture);
  assert.notEqual(legacyProof.result.status, 0, 'retired-format proof reports must fail verification');
  assert.match(legacyProof.report.platformProof.failures.join('\n'), /unrecognized package proof artifact/);
  evidence.cases.push({ name: 'retired-format-proof-rejected', status: 'passed' });

  evidence.status = 'passed';
  writeEvidence();
  assert.equal(evidence.cases.length, 4);
  assert.equal(evidence.cases.every((entry) => entry.status === 'passed'), true);
  assert.ok(fs.existsSync(evidencePath));
  t.diagnostic(`DEB/RPM retirement E2E evidence: ${evidencePath}`);
});

// CLI-only regression inventory (written before verifier changes):
// - local success must not certify missing GPG, remote, or pinned-key checks;
// - offline remote inventories and alternate keys must never certify publication;
// - all six shipped formats need byte-bound proof, not one report per OS;
// - playback receipts must not be mistaken for Linux package reports;
// - successful and failed default-path runs must use the candidate version;
// - a signing subkey must bind to the expected primary fingerprint.
test('draft verifier permits local inspection without certifying publication', () => {
  const base = fixtureRoot();
  const { release, proof, manifestPublicKey } = createFixture(base);
  const report = path.join(base, 'report.json');
  const result = run([
    '--local', release, '--proof-dir', proof, '--report', report,
    '--manifest-public-key', manifestPublicKey,
  ]);
  assert.equal(result.status, 0, result.stderr || result.stdout);
  const parsed = JSON.parse(fs.readFileSync(report, 'utf8'));
  assert.equal(parsed.status, 'passed');
  assert.equal(parsed.releaseProof, false);
  assert.equal(parsed.mode, 'inspection');
  assert.ok(parsed.publicationBlockers.includes('GPG verification must pass'));
  assert.ok(parsed.publicationBlockers.includes('live GitHub draft verification must pass'));
  assert.ok(parsed.publicationBlockers.includes('manifest must verify against repository-pinned keys'));
});

test('draft verifier requires proof for each shipped format', () => {
  for (const [name, asset] of Object.entries(proofAssets)) {
    const base = fixtureRoot();
    const { release, proof, manifestPublicKey } = createFixture(base);
    fs.rmSync(path.join(proof, `${name}.json`));
    const report = path.join(base, 'report.json');
    const result = run([
      '--local', release, '--proof-dir', proof, '--report', report,
      '--manifest-public-key', manifestPublicKey,
    ]);
    assert.notEqual(result.status, 0, `missing ${asset} must fail`);
    const parsed = JSON.parse(fs.readFileSync(report, 'utf8'));
    assert.ok(parsed.platformProof.missing.includes(asset), JSON.stringify(parsed.platformProof));
  }
});

test('draft verifier discovers per-format reports and ignores playback receipts', () => {
  const base = fixtureRoot();
  const { release, proof, manifestPublicKey } = createFixture(base);
  fs.writeFileSync(path.join(proof, 'appimage-playback.json'), JSON.stringify({
    schema: 'dacx.e2e.desktop-playback.v1', platform: 'linux', version, status: 'passed',
  }));
  fs.copyFileSync(path.join(proof, 'linux.json'), path.join(proof, 'linux-appimage-repeat.json'));
  const report = path.join(base, 'report.json');
  const result = run([
    '--local', release, '--proof-dir', proof, '--report', report,
    '--manifest-public-key', manifestPublicKey,
  ]);
  assert.equal(result.status, 0, result.stderr || result.stdout);
  const parsed = JSON.parse(fs.readFileSync(report, 'utf8'));
  assert.equal(parsed.platformProof.reports.length, primary.length + 1);
  assert.deepEqual(parsed.platformProof.failures, []);
});

test('every one of the six artifact proofs rejects stale native playback evidence', () => {
  for (const [name, artifact] of Object.entries(proofAssets)) {
    const base = fixtureRoot();
    const { release, proof, manifestPublicKey } = createFixture(base);
    const proofPath = path.join(proof, `${name}.json`);
    const proofData = JSON.parse(fs.readFileSync(proofPath, 'utf8'));
    proofData.checks.launch.playback.nativeLibraries.ffmpegVersion = 'n7.1.1';
    fs.writeFileSync(proofPath, JSON.stringify(proofData));
    const reportPath = path.join(base, 'report.json');
    const result = run([
      '--local', release, '--proof-dir', proof, '--report', reportPath,
      '--manifest-public-key', manifestPublicKey,
    ]);
    assert.notEqual(result.status, 0, `${artifact} accepted stale playback proof`);
    const report = JSON.parse(fs.readFileSync(reportPath, 'utf8'));
    assert.equal(report.platformProof.passed, false, `${artifact}`);
    assert.ok(report.platformProof.failures.some((failure) => failure.includes(`${name}.json`)));
  }
});

test('draft verifier rejects stale Flatpak app-ID-only or mismatched commit/ref proof', () => {
  // A status-only legacy binding, missing/malformed metadata commit, mismatched
  // artifact/installed commits, and an unrelated installed ref must all fail.
  for (const changes of [
    { mode: 'flatpak-app-id' },
    { flatpakCommit: null },
    { flatpakCommit: 'abc' },
    { artifactCommit: 'b'.repeat(64) },
    { installedCommit: 'b'.repeat(64) },
    { artifactRef: 'app/run.rosie.dacx/x86_64/beta' },
    { ref: 'run.rosie.dacx' },
    { appId: 'org.other.App' },
  ]) {
    const base = fixtureRoot();
    const { release, proof, manifestPublicKey } = createFixture(base);
    const proofPath = path.join(proof, 'linux-flatpak.json');
    const proofData = JSON.parse(fs.readFileSync(proofPath, 'utf8'));
    Object.assign(proofData.checks.executableBinding, changes);
    fs.writeFileSync(proofPath, JSON.stringify(proofData));
    const report = path.join(base, 'report.json');
    const result = run([
      '--local', release, '--proof-dir', proof, '--report', report,
      '--manifest-public-key', manifestPublicKey,
    ]);
    assert.notEqual(result.status, 0, `invalid binding: ${JSON.stringify(changes)}`);
    assert.match(JSON.parse(fs.readFileSync(report, 'utf8')).platformProof.failures.join('\n'),
      /Flatpak commit\/ref binding/);
  }
});

// Before verifier changes: reject package-v2 and playback-v1 reports, old or
// mismatched pins, paths outside the artifact, missing video frames, ineffective
// seeks, inactive subtitles, and platform-specific version spoofing.
test('draft CLI independently validates pinned video playback for all six formats', async (t) => {
  const artifactDir = path.join(root, 'test-results', 'e2e', 'platform-release-smoke');
  fs.mkdirSync(artifactDir, { recursive: true });
  const summaryPath = path.join(artifactDir, 'native-video-verifier.json');
  const summary = {
    schema: 'dacx.e2e.native-video-verifier.v2', synthetic: true,
    command: 'node --test scripts/verify-draft-release.e2e.test.cjs',
    status: 'running', cases: [],
  };
  const scenarios = [
    { name: 'legacy-package-v2', proofName: 'windows', schema: 'dacx.e2e.package.v2' },
    { name: 'legacy-playback-v1', proofName: 'macos', playbackSchema: 'dacx.e2e.desktop-playback.v1' },
    { name: 'missing-native-evidence', proofName: 'linux', missingEvidence: true },
    { name: 'old-ffmpeg', proofName: 'macos', ffmpegVersion: 'n6.0' },
    { name: 'old-mpv', proofName: 'windows', mpvVersion: 'mpv v0.39.0' },
    { name: 'actual-builder-log-linux', proofName: 'linux', mpvVersion: 'mpv v0.42.0', passed: true },
    { name: 'actual-builder-log-windows', proofName: 'windows', mpvVersion: 'mpv v0.42.0', passed: true },
    { name: 'actual-builder-log-macos-dirty', proofName: 'macos', ffmpegVersion: 'n9.0.2-dirty', mpvVersion: 'mpv v0.42.0-dirty', passed: true },
    { name: 'mpv-version-missing-v', proofName: 'linux', mpvVersion: 'mpv 0.42.0' },
    { name: 'mpv-dirty-on-windows', proofName: 'windows', mpvVersion: 'mpv v0.42.0-dirty' },
    { name: 'mpv-malformed-dirty-suffix', proofName: 'macos', mpvVersion: 'mpv v0.42.0-dirty-extra' },
    { name: 'malformed-ffmpeg', proofName: 'linux', ffmpegVersion: 'n9.0.2garbage' },
    { name: 'failed-native-status', proofName: 'windows', nativeStatus: 'failed' },
    { name: 'missing-platform', proofName: 'windows', receiptPlatform: null },
    { name: 'wrong-platform', proofName: 'macos', receiptPlatform: 'linux' },
    { name: 'outside-package-library', proofName: 'linux', loadedLibraryPath: '/usr/lib/libmpv.so.2' },
    { name: 'missing-path-status', proofName: 'windows', pathStatus: null },
    { name: 'missing-library-hash', proofName: 'linux', librarySha256: null },
    { name: 'missing-library-size', proofName: 'macos', libraryBytes: 0 },
    { name: 'missing-rendered-frame', proofName: 'linux', videoFrame: null },
    { name: 'empty-rendered-frame', proofName: 'windows', videoFrame: { width: 0 } },
    { name: 'missing-seek', proofName: 'macos', seek: null },
    { name: 'seek-does-not-advance', proofName: 'linux', seek: { actualPositionMs: 0 } },
    { name: 'missing-subtitles', proofName: 'windows', subtitles: null },
    { name: 'subtitle-not-active', proofName: 'macos', subtitles: { active: false } },
    { name: 'wrong-mac-slices', proofName: 'macos', architectures: ['arm64'] },
    { name: 'valid-mac-dirty', proofName: 'macos', ffmpegVersion: 'n9.0.2-dirty', mpvVersion: 'mpv v0.42.0-dirty', passed: true },
    { name: 'valid-win-pinned', proofName: 'windows', passed: true },
    { name: 'valid-linux-pinned', proofName: 'linux', passed: true },
  ];
  for (const scenario of scenarios) {
    await t.test(scenario.name, () => {
      const base = fixtureRoot();
      const { release, proof, manifestPublicKey } = createFixture(base);
      const proofPath = path.join(proof, `${scenario.proofName}.json`);
      const proofData = JSON.parse(fs.readFileSync(proofPath, 'utf8'));
      const playback = proofData.checks.launch.playback;
      if (scenario.missingEvidence) delete playback.nativeLibraries;
      if (scenario.schema) proofData.schema = scenario.schema;
      if (scenario.playbackSchema) playback.schema = scenario.playbackSchema;
      if (scenario.nativeStatus) playback.nativeLibraries.status = scenario.nativeStatus;
      if (scenario.ffmpegVersion !== undefined) playback.nativeLibraries.ffmpegVersion = scenario.ffmpegVersion;
      if (scenario.mpvVersion !== undefined) playback.nativeLibraries.mpvVersion = scenario.mpvVersion;
      if (scenario.loadedLibraryPath !== undefined) playback.nativeLibraries.loadedLibraryPath = scenario.loadedLibraryPath;
      if (scenario.pathStatus !== undefined) playback.nativeLibraries.pathStatus = scenario.pathStatus;
      if (scenario.librarySha256 !== undefined) playback.nativeLibraries.librarySha256 = scenario.librarySha256;
      if (scenario.libraryBytes !== undefined) playback.nativeLibraries.libraryBytes = scenario.libraryBytes;
      if (scenario.architectures !== undefined) playback.nativeLibraries.architectures = scenario.architectures;
      if (scenario.videoFrame !== undefined) {
        playback.videoFrame = scenario.videoFrame === null
          ? null
          : { ...playback.videoFrame, ...scenario.videoFrame };
      }
      if (scenario.seek !== undefined) {
        playback.seek = scenario.seek === null ? null : { ...playback.seek, ...scenario.seek };
      }
      if (scenario.subtitles !== undefined) {
        playback.subtitles = scenario.subtitles === null
          ? null
          : { ...playback.subtitles, ...scenario.subtitles };
      }
      if ('receiptPlatform' in scenario) playback.platform = scenario.receiptPlatform;
      fs.writeFileSync(proofPath, JSON.stringify(proofData));
      const reportPath = path.join(base, 'report.json');
      const result = run([
        '--local', release, '--proof-dir', proof, '--report', reportPath,
        '--manifest-public-key', manifestPublicKey,
      ]);
      const report = JSON.parse(fs.readFileSync(reportPath, 'utf8'));
      const entry = {
        name: scenario.name, reportPath, proofPath, exitCode: result.status,
        failures: report.platformProof.failures, status: 'failed',
      };
      summary.cases.push(entry);
      fs.writeFileSync(summaryPath, `${JSON.stringify(summary, null, 2)}\n`);
      assert.equal(report.platformProof.passed, scenario.passed === true, JSON.stringify(report.platformProof));
      assert.equal(result.status === 0, scenario.passed === true, result.stderr || result.stdout);
      assert.equal(report.releaseProof, false, 'synthetic fixtures cannot certify publication');
      if (!scenario.passed) assert.match(
        report.platformProof.failures.join('\n'),
        /nativeLibraries|playback.platform|videoFrame|seek|subtitle|schema|macOS native library/,
      );
      entry.status = 'passed';
      fs.writeFileSync(summaryPath, `${JSON.stringify(summary, null, 2)}\n`);
    });
  }
  summary.status = summary.cases.every((entry) => entry.status === 'passed') ? 'passed' : 'failed';
  fs.writeFileSync(summaryPath, `${JSON.stringify(summary, null, 2)}\n`);
  t.diagnostic(`Synthetic verifier native-video evidence: ${summaryPath}`);
});

function fixtureVerifier(base, manifestPublicKey) {
  const repo = path.join(base, 'verifier-repo');
  fs.mkdirSync(path.join(repo, 'scripts'), { recursive: true });
  fs.mkdirSync(path.join(repo, 'lib', 'services'), { recursive: true });
  for (const file of [
    'verify-draft-release.cjs',
    'github-cli.cjs',
    'native-release-proof.cjs',
  ]) {
    fs.copyFileSync(path.join(root, 'scripts', file), path.join(repo, 'scripts', file));
  }
  fs.writeFileSync(path.join(repo, 'package.json'), JSON.stringify({ version }));
  fs.writeFileSync(path.join(repo, 'lib', 'services', 'update_trust_config.dart'),
    `class UpdateTrustConfig { static const windowsManifestPublicKeysBase64 = ['${manifestPublicKey}']; }\n`);
  return { repo, executable: path.join(repo, 'scripts', 'verify-draft-release.cjs') };
}

test('draft verifier defaults reports to the candidate version, including argument failures', () => {
  const base = fixtureRoot();
  const { release, proof, manifestPublicKey } = createFixture(base);
  const { repo, executable } = fixtureVerifier(base, manifestPublicKey);
  const report = path.join(repo, 'test-results', 'release-proof', version, 'report.json');
  const args = ['--local', release, '--proof-dir', proof];
  assert.equal(run(args, {}, executable).status, 0);
  assert.equal(JSON.parse(fs.readFileSync(report, 'utf8')).version, version);
  assert.notEqual(run([...args, '--unknown-option'], {}, executable).status, 0);
  assert.equal(JSON.parse(fs.readFileSync(report, 'utf8')).releaseProof, false);
  assert.equal(fs.existsSync(`${report}.log`), true);
  assert.equal(fs.existsSync(path.join(repo, 'test-results', 'release-proof', 'unknown')), false);
});

test('draft verifier does not promote unavailable GPG with allow-gpg-skip', () => {
  const base = fixtureRoot();
  const { release, proof, manifestPublicKey } = createFixture(base);
  const report = path.join(base, 'report.json');
  const result = run([
    '--local', release, '--proof-dir', proof, '--report', report,
    '--manifest-public-key', manifestPublicKey,
    '--inspect', '--verify-signatures', '--allow-gpg-skip', '--gpg-fingerprint', 'A'.repeat(40),
  ], { PATH: '' });
  assert.equal(result.status, 0, result.stderr || result.stdout);
  const parsed = JSON.parse(fs.readFileSync(report, 'utf8'));
  assert.equal(parsed.signatures.status, 'skipped');
  assert.equal(parsed.releaseProof, false);
  assert.ok(parsed.publicationBlockers.includes('GPG verification must pass'));
});

test('draft verifier rejects legacy package proof schemas', () => {
  const base = fixtureRoot();
  const { release, proof, manifestPublicKey } = createFixture(base);
  const proofPath = path.join(proof, 'linux.json');
  const proofData = JSON.parse(fs.readFileSync(proofPath, 'utf8'));
  proofData.schema = 'dacx.e2e.package.v1';
  fs.writeFileSync(proofPath, `${JSON.stringify(proofData)}\n`);
  const report = path.join(base, 'report.json');
  const result = run([
    '--local', release,
    '--proof-dir', proof,
    '--report', report,
    '--allow-gpg-skip',
    '--no-remote',
    '--manifest-public-key', manifestPublicKey,
  ]);
  assert.notEqual(result.status, 0);
  assert.match(
    JSON.parse(fs.readFileSync(report, 'utf8')).platformProof.failures.join('\n'),
    /schema must be dacx\.e2e\.package\.v3/,
  );
});

test('draft verifier rejects a platform proof bound to different artifact bytes', () => {
  const base = fixtureRoot();
  const { release, proof, manifestPublicKey } = createFixture(base);
  const proofPath = path.join(proof, 'windows.json');
  const proofData = JSON.parse(fs.readFileSync(proofPath, 'utf8'));
  proofData.artifact.sha256 = '0'.repeat(64);
  fs.writeFileSync(proofPath, `${JSON.stringify(proofData)}\n`);
  const report = path.join(base, 'report.json');
  const result = run([
    '--local', release,
    '--proof-dir', proof,
    '--report', report,
    '--allow-gpg-skip',
    '--no-remote',
    '--manifest-public-key', manifestPublicKey,
  ]);
  assert.notEqual(result.status, 0);
  assert.match(
    JSON.parse(fs.readFileSync(report, 'utf8')).platformProof.failures.join('\n'),
    /artifact sha256 must match/,
  );
});

test('draft verifier rejects an extra local staging file', () => {
  const base = fixtureRoot();
  const { release, proof, manifestPublicKey } = createFixture(base);
  fs.writeFileSync(path.join(release, 'README.txt'), 'not a release asset\n');
  const report = path.join(base, 'report.json');
  const result = run([
    '--local', release,
    '--proof-dir', proof,
    '--report', report,
    '--allow-gpg-skip',
    '--no-remote',
    '--manifest-public-key', manifestPublicKey,
  ]);
  assert.notEqual(result.status, 0);
  const parsed = JSON.parse(fs.readFileSync(report, 'utf8'));
  assert.deepEqual(parsed.primaryAssets.unrecognizedArtifacts, ['README.txt']);
});

test('draft verifier requires the proof version at the top level', () => {
  const base = fixtureRoot();
  const { release, proof, manifestPublicKey } = createFixture(base);
  const proofPath = path.join(proof, 'linux.json');
  const reportData = JSON.parse(fs.readFileSync(proofPath, 'utf8'));
  delete reportData.version;
  fs.writeFileSync(proofPath, `${JSON.stringify(reportData)}\n`);
  const report = path.join(base, 'report.json');
  const result = run([
    '--local', release,
    '--proof-dir', proof,
    '--report', report,
    '--allow-gpg-skip',
    '--no-remote',
    '--manifest-public-key', manifestPublicKey,
  ]);
  assert.notEqual(result.status, 0);
  assert.match(
    JSON.parse(fs.readFileSync(report, 'utf8')).platformProof.failures.join('\n'),
    /version must be/,
  );
});

test('draft verifier fails closed and still writes report when asset is missing', () => {
  const base = fixtureRoot();
  const { release, proof, manifestPublicKey } = createFixture(base);
  fs.rmSync(path.join(release, 'Dacx-macOS.dmg'));
  const report = path.join(base, 'report.json');
  const result = run([
    '--local', release,
    '--proof-dir', proof,
    '--report', report,
    '--allow-gpg-skip',
    '--no-remote',
    '--manifest-public-key', manifestPublicKey,
  ]);
  assert.notEqual(result.status, 0);
  const parsed = JSON.parse(fs.readFileSync(report, 'utf8'));
  assert.equal(parsed.releaseProof, false);
  assert.ok(parsed.primaryAssets.missing.includes('Dacx-macOS.dmg'));
});

test('draft verifier rejects a tampered Windows manifest signature', () => {
  const base = fixtureRoot();
  const { release, proof, manifestPublicKey } = createFixture(base);
  fs.writeFileSync(
    path.join(release, 'Dacx-update-manifest-Windows-x64.json.sig'),
    `${Buffer.alloc(64, 0).toString('base64')}\n`,
  );
  const report = path.join(base, 'report.json');
  const result = run([
    '--local', release,
    '--proof-dir', proof,
    '--report', report,
    '--allow-gpg-skip',
    '--no-remote',
    '--manifest-public-key', manifestPublicKey,
  ]);
  assert.notEqual(result.status, 0);
  const parsed = JSON.parse(fs.readFileSync(report, 'utf8'));
  assert.equal(parsed.manifest.status, 'failed');
  assert.match(parsed.manifest.reason, /signature/i);
});

test('draft verifier rejects remote digest or size drift', () => {
  const base = fixtureRoot();
  const { release, proof, remoteAssetsPath, manifestPublicKey } = createFixture(base);
  const remote = JSON.parse(fs.readFileSync(remoteAssetsPath, 'utf8'));
  const target = remote.find((asset) => asset.name === 'Dacx-Windows-x64.msi');
  target.digest = `sha256:${'0'.repeat(64)}`;
  target.size += 1;
  fs.writeFileSync(remoteAssetsPath, JSON.stringify(remote, null, 2) + '\n');
  const report = path.join(base, 'report.json');
  const result = run([
    '--local', release,
    '--proof-dir', proof,
    '--report', report,
    '--allow-gpg-skip',
    '--remote',
    '--remote-assets-file', remoteAssetsPath,
    '--manifest-public-key', manifestPublicKey,
  ]);
  assert.notEqual(result.status, 0);
  const parsed = JSON.parse(fs.readFileSync(report, 'utf8'));
  assert.equal(parsed.remote.status, 'failed');
  assert.ok(parsed.remote.digestMismatches.includes('Dacx-Windows-x64.msi'));
  assert.ok(parsed.remote.sizeMismatches.includes('Dacx-Windows-x64.msi'));
});

test('draft verifier hashes downloaded remote bytes when digest is absent', () => {
  const base = fixtureRoot();
  const { release, proof, remoteAssetsPath, manifestPublicKey } = createFixture(base);
  const remote = JSON.parse(fs.readFileSync(remoteAssetsPath, 'utf8'));
  for (const asset of remote) {
    delete asset.digest;
    asset.browser_download_url = `data:application/octet-stream;base64,${fs
      .readFileSync(path.join(release, asset.name))
      .toString('base64')}`;
  }
  fs.writeFileSync(remoteAssetsPath, `${JSON.stringify(remote)}\n`);
  const report = path.join(base, 'report.json');
  const result = run([
    '--local', release,
    '--proof-dir', proof,
    '--report', report,
    '--allow-gpg-skip',
    '--inspect',
    '--remote',
    '--remote-assets-file', remoteAssetsPath,
    '--manifest-public-key', manifestPublicKey,
  ]);
  assert.equal(result.status, 0, result.stderr || result.stdout);
  const parsed = JSON.parse(fs.readFileSync(report, 'utf8'));
  assert.equal(parsed.remote.status, 'passed');
  assert.deepEqual(parsed.remote.digestMismatches, []);
  assert.deepEqual(parsed.remote.sizeMismatches, []);
});

// gpg-agent puts its sockets inside GNUPGHOME. macOS temp paths are long
// enough to push them past the 104-byte Unix socket limit, and the agent then
// fails to start ("IPC connect call failed"). Keep the home short on POSIX.
function shortGpgHome() {
  const root = process.env.DACX_TEST_GPG_HOME_ROOT ||
    (process.platform === 'win32' ? os.tmpdir() : '/tmp');
  const home = fs.mkdtempSync(path.join(root, 'dxg-'));
  fs.chmodSync(home, 0o700);
  return home;
}

test('draft verifier requires live draft, pinned keys and GPG primary/subkey binding for publication', {
  skip: !HAS_GPG || process.platform === 'win32',
}, (t) => {
  const base = fixtureRoot();
  const { release, proof, remoteAssetsPath, manifestPublicKey } = createFixture(base);
  const { repo, executable } = fixtureVerifier(base, manifestPublicKey);
  const gpgHome = shortGpgHome();
  const bin = path.join(base, 'bin');
  fs.mkdirSync(bin);
  const env = { GNUPGHOME: gpgHome, PATH: `${bin}${path.delimiter}${process.env.PATH}` };
  t.after(() => {
    spawnSync('gpgconf', ['--kill', 'gpg-agent'], { env: { ...process.env, ...env }, stdio: 'ignore' });
    fs.rmSync(gpgHome, { recursive: true, force: true });
  });
  function gpg(args) {
    const result = spawnSync('gpg', ['--batch', '--pinentry-mode', 'loopback', '--passphrase', '', ...args], {
      env: { ...process.env, ...env }, encoding: 'utf8',
    });
    assert.equal(result.status, 0, result.stderr || result.stdout);
    return result.stdout;
  }
  gpg(['--quick-gen-key', 'Dacx Subkey Test <dacx-subkey@example.invalid>', 'ed25519', 'cert', '0']);
  const fingerprint = gpg(['--with-colons', '--list-keys']).match(/^fpr:::::::::([A-F0-9]+):$/mu)?.[1];
  assert.ok(fingerprint);
  gpg(['--quick-add-key', fingerprint, 'ed25519', 'sign', '0']);
  const fingerprints = [...gpg(['--with-colons', '--list-keys']).matchAll(/^fpr:::::::::([A-F0-9]+):$/gmu)].map((m) => m[1]);
  assert.equal(fingerprints.length, 2);
  fs.writeFileSync(path.join(base, 'gpg-public.asc'), gpg(['--armor', '--export', fingerprint]));
  for (const name of [...primary, ...checksums]) {
    gpg(['--yes', '--armor', '--detach-sign', '--local-user', `${fingerprints[1]}!`,
      '--output', path.join(release, `${name}.asc`), path.join(release, name)]);
  }
  // An isolated, read-only GitHub CLI transport. Never calls the real gh/network.
  fs.writeFileSync(path.join(bin, 'gh'), `#!${process.execPath}
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const args = process.argv.slice(2);
if (args.length !== 4 || args[0] !== 'api' || args[1] !== '--method' || args[2] !== 'GET' || !args[3].endsWith('/releases?per_page=100')) process.exit(90);
const release = ${JSON.stringify(release)};
const assets = fs.readdirSync(release).map(name => {
  const bytes = fs.readFileSync(path.join(release, name));
  return { name, size: bytes.length, digest: 'sha256:' + crypto.createHash('sha256').update(bytes).digest('hex') };
});
console.log(JSON.stringify([{ tag_name: ${JSON.stringify(`v${version}`)}, draft: true, assets }]));
`, { mode: 0o755 });
  // Refresh the offline inventory after replacing placeholder signatures.
  fs.writeFileSync(remoteAssetsPath, JSON.stringify(fs.readdirSync(release).map((name) => ({
    name, size: fs.statSync(path.join(release, name)).size, digest: `sha256:${sha256(path.join(release, name))}`,
  }))));
  const args = ['--local', release, '--proof-dir', proof, '--remote', '--verify-signatures'];
  function check(name, extra, expectedProof, overrides = {}) {
    const report = path.join(base, `${name}.json`);
    const result = run([...args, '--report', report, ...extra], {
      ...env, GPG_FINGERPRINT: fingerprint, RELEASE_GPG_FINGERPRINT: '', ...overrides,
    }, executable);
    const inspection = extra.includes('--inspect');
    assert.equal(result.status, expectedProof || inspection ? 0 : 1,
      `${name}: ${result.stderr || result.stdout}`);
    const parsed = JSON.parse(fs.readFileSync(report, 'utf8'));
    assert.equal(parsed.releaseProof, expectedProof, `${name}: ${JSON.stringify(parsed.publicationBlockers)}`);
    assert.equal(parsed.mode, inspection ? 'inspection' : 'publication');
    assert.equal(parsed.status, expectedProof || inspection ? 'passed' : 'failed');
    return parsed;
  }
  const published = check('publication', [], true);
  assert.equal(published.signatures.status, 'passed');
  for (const signature of published.signatures.checks) {
    assert.equal(signature.actualFingerprint, fingerprints[1]);
    assert.equal(signature.primaryFingerprint, fingerprint);
  }
  check('offline-inventory', ['--remote-assets-file', remoteAssetsPath], false);
  check('explicit-inspection', ['--inspect', '--remote-assets-file', remoteAssetsPath], false);
  check('inspect-even-complete', ['--inspect'], false);
  check('no-remote', ['--no-remote'], false);
  check('explicit-gpg-pin', ['--gpg-fingerprint', fingerprint], true, { GPG_FINGERPRINT: '' });
  check('explicit-gpg-pin-overrides-env', ['--gpg-fingerprint', fingerprint], true, { GPG_FINGERPRINT: '0'.repeat(40) });
  const alternate = crypto.generateKeyPairSync('ed25519').publicKey.export({ format: 'der', type: 'spki' }).subarray(-32).toString('base64');
  fs.writeFileSync(path.join(repo, 'lib', 'services', 'update_trust_config.dart'),
    `class UpdateTrustConfig { static const windowsManifestPublicKeysBase64 = ['${alternate}']; }\n`);
  check('alternate-manifest-key', ['--manifest-public-key', manifestPublicKey], false);
  t.diagnostic(`Repeatable CLI reports and raw logs: ${base}`);
});

test('draft verifier cannot exit successfully for requested publication with missing proof', () => {
  // Either publication check opts into the fail-closed publication contract.
  // Offline remote evidence, skipped GPG, and alternate keys cannot green it.
  const base = fixtureRoot();
  const { release, proof, remoteAssetsPath, manifestPublicKey } = createFixture(base);
  for (const extra of [
    ['--remote', '--remote-assets-file', remoteAssetsPath],
    ['--verify-signatures', '--allow-gpg-skip', '--gpg-fingerprint', 'A'.repeat(40)],
    ['--remote', '--remote-assets-file', remoteAssetsPath,
      '--verify-signatures', '--allow-gpg-skip', '--gpg-fingerprint', 'A'.repeat(40)],
  ]) {
    const report = path.join(base, `requested-${extra.length}.json`);
    const result = run([
      '--local', release, '--proof-dir', proof, '--report', report,
      '--manifest-public-key', manifestPublicKey, ...extra,
    ], { PATH: '' });
    assert.notEqual(result.status, 0, JSON.stringify(extra));
    const parsed = JSON.parse(fs.readFileSync(report, 'utf8'));
    assert.equal(parsed.releaseProof, false);
    assert.equal(parsed.status, 'failed');
    assert.equal(parsed.mode, 'publication');
    assert.ok(parsed.publicationBlockers.length > 0);
  }
});

test('draft verifier rejects a wrong GPG signer fingerprint', { skip: !HAS_GPG }, (t) => {
  const base = fixtureRoot();
  const { release, proof, manifestPublicKey } = createFixture(base);
  const gpgHome = shortGpgHome();
  const env = { GNUPGHOME: gpgHome };
  t.after(() => {
    spawnSync('gpgconf', ['--kill', 'gpg-agent'], {
      env: { ...process.env, ...env },
      stdio: 'ignore',
    });
    fs.rmSync(gpgHome, { recursive: true, force: true });
  });
  const generated = spawnSync('gpg', [
    '--batch', '--pinentry-mode', 'loopback', '--passphrase', '',
    '--quick-gen-key', 'Dacx Test <dacx@example.invalid>', 'ed25519', 'sign', '0',
  ], { env: { ...process.env, ...env }, encoding: 'utf8' });
  assert.equal(generated.status, 0, generated.stderr || generated.stdout);
  const listed = spawnSync('gpg', ['--batch', '--with-colons', '--list-keys'], {
    env: { ...process.env, ...env }, encoding: 'utf8',
  });
  const fingerprint = listed.stdout.match(/^fpr:::::::::([A-F0-9]+):$/mu)?.[1];
  assert.ok(fingerprint);
  for (const name of [...primary, ...checksums]) {
    const signed = spawnSync('gpg', [
      '--batch', '--yes', '--armor', '--detach-sign', '--local-user', fingerprint,
      '--output', path.join(release, `${name}.asc`), path.join(release, name),
    ], { env: { ...process.env, ...env }, encoding: 'utf8' });
    assert.equal(signed.status, 0, signed.stderr || signed.stdout);
  }
  const report = path.join(base, 'report.json');
  const result = run([
    '--local', release,
    '--proof-dir', proof,
    '--report', report,
    '--verify-signatures',
    '--gpg-fingerprint', '0'.repeat(40),
    '--no-remote',
    '--manifest-public-key', manifestPublicKey,
  ], env);
  assert.notEqual(result.status, 0);
  const parsed = JSON.parse(fs.readFileSync(report, 'utf8'));
  assert.equal(parsed.signatures.status, 'failed');
  assert.ok(parsed.signatures.fingerprintMismatches.length > 0);
});

test('draft verifier emits report and redacted raw log on argument failure', () => {
  const base = fixtureRoot();
  const report = path.join(base, 'report.json');
  const result = run(['--report', report, '--unknown-option']);
  assert.notEqual(result.status, 0);
  assert.equal(fs.existsSync(report), true);
  assert.equal(fs.existsSync(`${report}.log`), true);
  const parsed = JSON.parse(fs.readFileSync(report, 'utf8'));
  assert.equal(parsed.status, 'failed');
  assert.equal(parsed.releaseProof, false);
  assert.match(fs.readFileSync(`${report}.log`, 'utf8'), /missing value|unknown option/i);
});

test('pinned trust config yields every rotation key as 32-byte Ed25519', () => {
  const { readPinnedManifestPublicKeys } = require('./verify-draft-release.cjs');
  const keys = readPinnedManifestPublicKeys();
  assert.ok(keys.length >= 1);
  for (const key of keys) assert.equal(Buffer.from(key, 'base64').length, 32);
});

test('manifest signed by a later rotation key verifies against the key list', () => {
  const { verifyManifest } = require('./verify-draft-release.cjs');
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'dacx-rotation-'));
  try {
    fs.writeFileSync(path.join(dir, 'Dacx-Windows-x64.msi'), 'msi');
    const msiHash = crypto.createHash('sha256').update('msi').digest('hex');
    const manifest = `${JSON.stringify({
      schema: 1,
      app: 'Dacx',
      platform: 'Windows-x64',
      version: '1.0.1',
      assets: { 'Dacx-Windows-x64.msi': msiHash },
    }, null, 2)}\n`;
    fs.writeFileSync(path.join(dir, 'Dacx-update-manifest-Windows-x64.json'), manifest);
    const raw = (pair) => {
      const der = pair.publicKey.export({ format: 'der', type: 'spki' });
      return der.subarray(der.length - 32).toString('base64');
    };
    const current = crypto.generateKeyPairSync('ed25519');
    const next = crypto.generateKeyPairSync('ed25519');
    fs.writeFileSync(
      path.join(dir, 'Dacx-update-manifest-Windows-x64.json.sig'),
      `${crypto.sign(null, Buffer.from(manifest), next.privateKey).toString('base64')}\n`,
    );
    const both = verifyManifest(dir, '1.0.1', [raw(current), raw(next)]);
    assert.equal(both.checks.signature, true);
    const onlyCurrent = verifyManifest(dir, '1.0.1', [raw(current)]);
    assert.equal(onlyCurrent.checks.signature, false);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
