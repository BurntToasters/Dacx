import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/packaged_e2e_probe.dart';

import '../support/audit10_report.dart';

const _activeSubtitle = 'Dacx release smoke fixture subtitle';
const _onePixelPng =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADUlEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC';

({File video, File subtitles, File screenshot}) _createProbeFixtures(
  Directory root,
) {
  final video = File('${root.path}${Platform.pathSeparator}fixture.avi')
    ..writeAsBytesSync(List<int>.generate(128, (index) => index));
  final subtitles = File('${root.path}${Platform.pathSeparator}fixture.srt')
    ..writeAsStringSync('''1
00:00:00,000 --> 00:00:05,000
$_activeSubtitle
''');
  return (
    video: video,
    subtitles: subtitles,
    screenshot: File('${root.path}${Platform.pathSeparator}frame.png'),
  );
}

Future<HeadlessPlayerService> _probePlayer({
  String ffmpegVersion = 'n9.0.2',
}) async {
  final player = HeadlessPlayerService();
  await player.setProperty('ffmpeg-version', ffmpegVersion);
  await player.setProperty('mpv-version', 'mpv v0.42.0');
  await player.setProperty('time-pos', '1.0');
  await player.setProperty('video-params/w', '1');
  await player.setProperty('video-params/h', '1');
  await player.setProperty('sub-text', _activeSubtitle);
  player.screenshotResult = base64Decode(_onePixelPng);
  return player;
}

void main() {
  final summary = Audit10Report('packaged-native-gate', expectedIds: ['R1']);
  tearDownAll(summary.write);

  setUpAll(() {
    // A deliberately unrelated host library lets the probe exercise every
    // media receipt field while the packaged-library identity check stays red.
    final unbundledLibrary = Platform.isMacOS
        ? '/usr/lib/libSystem.B.dylib'
        : Platform.isWindows
        ? 'kernel32.dll'
        : 'libc.so.6';
    MediaKit.ensureInitialized(libmpv: unbundledLibrary);
  });

  test('old bundled FFmpeg cannot produce release playback proof', () async {
    final root = await Directory.systemTemp.createTemp('dacx-old-decoder-');
    addTearDown(() => root.delete(recursive: true));
    final fixtures = _createProbeFixtures(root);
    final receipt = File('${root.path}/receipt.json');
    final player = await _probePlayer(ffmpegVersion: 'n6.0');
    final probe = PackagedE2eProbe(
      player: player,
      reportPath: receipt.path,
      frameScreenshotPath: fixtures.screenshot.path,
      expectedVersion: '1.1.0-beta.1',
      runId: 'old-decoder',
      fixturePath: fixtures.video.path,
      subtitleFixturePath: fixtures.subtitles.path,
      installedVersion: () async => '1.1.0-beta.1',
    );
    await probe.recordDuration(const Duration(seconds: 6));
    await probe.recordPlaying(true);
    final decoded =
        jsonDecode(receipt.readAsStringSync()) as Map<String, dynamic>;
    final native = decoded['checks']['nativeLibraries'] as Map<String, dynamic>;
    expect(native['ffmpegVersion'], 'n6.0');
    expect(native['mpvVersion'], 'mpv v0.42.0');
    expect(native['status'], 'failed');
    expect(decoded['status'], 'failed');
    expect(decoded['releaseProof'], isFalse);
    final artifact = File(
      'test-results/e2e/${Platform.operatingSystem}/packaged-native-receipt.json',
    );
    artifact.parent.createSync(recursive: true);
    receipt.copySync(artifact.path);
    summary.pass('R1');
  });

  test('packaged probe records frame, seek and subtitle evidence but rejects a host library', () async {
    final root = await Directory.systemTemp.createTemp('dacx-packaged-probe-');
    addTearDown(() => root.delete(recursive: true));
    final fixtures = _createProbeFixtures(root);
    final report = File('${root.path}${Platform.pathSeparator}receipt.json');
    final player = await _probePlayer();
    final probe = PackagedE2eProbe(
      player: player,
      reportPath: report.path,
      frameScreenshotPath: fixtures.screenshot.path,
      expectedVersion: '1.0.0-beta.1',
      runId: 'probe-e2e-run',
      fixturePath: fixtures.video.path,
      subtitleFixturePath: fixtures.subtitles.path,
      installedVersion: () async => '1.0.0-beta.1',
    );

    await probe.recordDuration(const Duration(seconds: 6));
    expect(report.existsSync(), isFalse);
    await probe.recordPlaying(true);

    final decoded =
        jsonDecode(report.readAsStringSync()) as Map<String, dynamic>;
    expect(decoded['schema'], 'dacx.e2e.desktop-playback.v2');
    expect(decoded['version'], '1.0.0-beta.1');
    expect(decoded['runId'], 'probe-e2e-run');
    expect(decoded['status'], 'failed');
    expect(decoded['releaseProof'], isFalse);
    expect(decoded['checks']['durationMs'], 6000);
    expect(decoded['checks']['playing'], isTrue);
    expect(decoded['checks']['error'], isNull);
    expect(decoded['checks']['advancedPlayback']['roundTrip'], isTrue);
    expect(decoded['fixture']['sha256'], hasLength(64));
    expect(decoded['fixture']['subtitleSha256'], hasLength(64));
    expect(decoded['checks']['nativeLibraries']['mpvVersion'], 'mpv v0.42.0');
    expect(decoded['checks']['nativeLibraries']['status'], 'failed');
    expect(decoded['checks']['videoFrame']['status'], 'passed');
    expect(decoded['checks']['seek']['status'], 'passed');
    expect(decoded['checks']['subtitles']['active'], isTrue);
    expect(fixtures.screenshot.existsSync(), isTrue);
    expect(decoded['checks']['videoFrame']['path'], fixtures.screenshot.path);
    expect(decoded['checks']['videoFrame']['sha256'], hasLength(64));
    expect(player.properties['audio-delay'], '0');
    expect(player.properties['sub-delay'], '0');
  });

  test('packaged probe fails receipt on installed version mismatch', () async {
    final root = await Directory.systemTemp.createTemp('dacx-packaged-probe-');
    addTearDown(() => root.delete(recursive: true));
    final fixtures = _createProbeFixtures(root);
    final report = File('${root.path}${Platform.pathSeparator}receipt.json');
    final probe = PackagedE2eProbe(
      player: await _probePlayer(),
      reportPath: report.path,
      frameScreenshotPath: fixtures.screenshot.path,
      expectedVersion: '1.0.0',
      runId: 'probe-version-mismatch',
      fixturePath: fixtures.video.path,
      subtitleFixturePath: fixtures.subtitles.path,
      installedVersion: () async => '1.0.0-beta.1',
    );

    await probe.recordDuration(const Duration(seconds: 6));
    await probe.recordPlaying(true);

    final decoded =
        jsonDecode(report.readAsStringSync()) as Map<String, dynamic>;
    expect(decoded['status'], 'failed');
    expect(decoded['releaseProof'], isFalse);
    expect(decoded['checks']['installedVersion'], '1.0.0-beta.1');
  });

  test(
    'packaged probe invalidates proof after a later playback error',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'dacx-packaged-probe-',
      );
      addTearDown(() => root.delete(recursive: true));
      final fixtures = _createProbeFixtures(root);
      final report = File('${root.path}${Platform.pathSeparator}receipt.json');
      final probe = PackagedE2eProbe(
        player: await _probePlayer(),
        reportPath: report.path,
        frameScreenshotPath: fixtures.screenshot.path,
        expectedVersion: '1.0.0-beta.1',
        runId: 'probe-late-error',
        fixturePath: fixtures.video.path,
        subtitleFixturePath: fixtures.subtitles.path,
        installedVersion: () async => '1.0.0-beta.1',
      );

      await probe.recordDuration(const Duration(seconds: 6));
      await probe.recordPlaying(true);
      probe.recordError(StateError('decoder stopped'));

      final decoded =
          jsonDecode(report.readAsStringSync()) as Map<String, dynamic>;
      expect(decoded['status'], 'failed');
      expect(decoded['releaseProof'], isFalse);
      expect(decoded['checks']['error'], contains('decoder stopped'));
    },
  );
}
