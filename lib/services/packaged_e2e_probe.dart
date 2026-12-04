import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
// This path is not exported publicly; release proof needs media_kit's actual
// resolved loader path rather than a separately reconstructed guess.
// ignore: implementation_imports
import 'package:media_kit/src/player/native/core/native_library.dart';
import 'package:path/path.dart' as p;

import '../playback/native_lib_policy.dart';
import '../playback/native_runtime_probe.dart';
import 'player_service.dart';
import 'update_service.dart';

/// Opt-in release-candidate probe used by packaged E2E automation.
///
/// Normal launches never create this probe. The package harness must provide
/// every DACX_E2E value and explicitly set DACX_E2E_PACKAGED_PROBE=1.
class PackagedE2eProbe {
  PackagedE2eProbe({
    required this._player,
    required this.reportPath,
    required this.frameScreenshotPath,
    required this.expectedVersion,
    required this.runId,
    required this.fixturePath,
    required this.subtitleFixturePath,
    required this._installedVersion,
  });

  final IPlayerService _player;
  final Future<String> Function() _installedVersion;
  final String reportPath;
  final String frameScreenshotPath;
  final String expectedVersion;
  final String runId;
  final String fixturePath;
  final String subtitleFixturePath;

  Duration _duration = Duration.zero;
  bool _playing = false;
  String? _error;
  bool _completing = false;
  bool _completed = false;
  Map<String, Object?>? _lastReport;

  static Future<PackagedE2eProbe?> fromEnvironment({
    required IPlayerService player,
  }) async {
    final environment = Platform.environment;
    if (environment['DACX_E2E_PACKAGED_PROBE'] != '1') return null;
    final report = environment['DACX_E2E_REPORT']?.trim() ?? '';
    final frame = environment['DACX_E2E_FRAME_SCREENSHOT']?.trim() ?? '';
    final version = environment['DACX_E2E_VERSION']?.trim() ?? '';
    final run = environment['DACX_E2E_RUN_ID']?.trim() ?? '';
    final fixture = environment['DACX_E2E_FIXTURE']?.trim() ?? '';
    final subtitleFixture =
        environment['DACX_E2E_SUBTITLE_FIXTURE']?.trim() ?? '';
    if (report.isEmpty ||
        frame.isEmpty ||
        version.isEmpty ||
        run.isEmpty ||
        fixture.isEmpty ||
        subtitleFixture.isEmpty) {
      return null;
    }
    return PackagedE2eProbe(
      player: player,
      reportPath: report,
      frameScreenshotPath: frame,
      expectedVersion: version,
      runId: run,
      fixturePath: fixture,
      subtitleFixturePath: subtitleFixture,
      installedVersion: UpdateService.currentVersionFromPlatform,
    );
  }

  Future<void> recordDuration(Duration value) async {
    if (value > _duration) _duration = value;
    await _maybeComplete();
  }

  Future<void> recordPlaying(bool value) async {
    _playing = value;
    await _maybeComplete();
  }

  void recordError(Object value) {
    _error ??= value.toString();
    final previous = _lastReport;
    if (!_completed || previous == null) return;
    final previousChecks = previous['checks'];
    final checks = previousChecks is Map
        ? Map<String, Object?>.from(previousChecks)
        : <String, Object?>{};
    checks['error'] = _error;
    try {
      _writeReport({
        ...previous,
        'status': 'failed',
        'releaseProof': false,
        'checks': checks,
      });
    } on FileSystemException {
      // Remove stale passing proof if invalidation cannot be persisted.
      final output = File(reportPath);
      if (output.existsSync()) output.deleteSync();
    }
  }

  Future<void> _maybeComplete() async {
    if (_completed || _completing || !_playing || _duration <= Duration.zero) {
      return;
    }
    final playingAtProbeStart = _playing;
    _completing = true;
    var audioSet = false;
    var subtitleDelaySet = false;
    var subtitleAdded = false;
    String? audioRead;
    String? subtitleDelayRead;
    String installed = '';
    Map<String, Object?>? frame;
    Map<String, Object?>? subtitle;
    Map<String, Object?>? seek;
    Map<String, Object?>? nativeLibraries;
    Map<String, Object?>? fixture;
    var nativeAccepted = false;
    var fixtureExists = false;
    var subtitleFixtureExists = false;
    var versionMatches = false;
    try {
      installed = await _installedVersion();
      versionMatches = installed == expectedVersion;
      audioSet = await _player.setProperty('audio-delay', '0.100');
      subtitleDelaySet = await _player.setProperty('sub-delay', '-0.100');
      audioRead = await _player.getProperty('audio-delay');
      subtitleDelayRead = await _player.getProperty('sub-delay');

      final ffmpegVersion = await _player.getProperty('ffmpeg-version');
      final mpvVersion = await _player.getProperty('mpv-version');
      final loadedLibraryPath = Platform.isLinux
          ? NativeRuntimeProbe.loadedLinuxLibmpvPath()
          : Platform.isMacOS
          ? NativeRuntimeProbe.loadedMacLibmpvPath(
              requestedLibraryPath: NativeLibrary.path,
            )
          : NativeLibrary.path;
      final executablePath = Platform.resolvedExecutable;
      final expectedLibraryPath =
          NativeRuntimeProbe.expectedBundledLibmpvPath();
      final loadedAbsolutePath = loadedLibraryPath == null
          ? null
          : p.normalize(p.absolute(loadedLibraryPath));
      final expectedAbsolutePath = expectedLibraryPath == null
          ? null
          : p.normalize(p.absolute(expectedLibraryPath));
      final macFrameworkAlias = loadedAbsolutePath?.replaceFirst(
        RegExp(r'/Mpv\.framework/Versions/(?:A|Current)/Mpv$'),
        '/Mpv.framework/Mpv',
      );
      final pathMatches =
          loadedAbsolutePath != null &&
          expectedAbsolutePath != null &&
          (Platform.isWindows
              ? loadedAbsolutePath.toLowerCase() ==
                    expectedAbsolutePath.toLowerCase()
              : Platform.isMacOS
              ? macFrameworkAlias == expectedAbsolutePath
              : loadedAbsolutePath == expectedAbsolutePath);
      final libraryFile = loadedAbsolutePath == null
          ? null
          : File(loadedAbsolutePath);
      final libraryExists = libraryFile?.existsSync() ?? false;
      final libraryBytes = libraryExists ? await libraryFile!.length() : 0;
      final librarySha256 = libraryExists
          ? await _sha256File(libraryFile!)
          : null;
      final versionsAccepted = NativeLibPolicy.acceptsRuntime(
        ffmpegVersion: ffmpegVersion,
        mpvVersion: mpvVersion,
        os: Platform.operatingSystem,
      );
      final architectures = Platform.isMacOS && loadedAbsolutePath != null
          ? await _macLibraryArchitectures(loadedAbsolutePath)
          : null;
      final architectureStatus =
          (architectures?['architectureCheck'] as Map?)?['status'];
      nativeAccepted =
          versionsAccepted &&
          pathMatches &&
          librarySha256 != null &&
          libraryBytes > 0 &&
          (architectures == null || architectureStatus == 'passed');
      nativeLibraries = {
        'status': nativeAccepted ? 'passed' : 'failed',
        'ffmpegVersion': ffmpegVersion,
        'mpvVersion': mpvVersion,
        'loadedLibraryPath': loadedAbsolutePath,
        'executablePath': p.normalize(p.absolute(executablePath)),
        'expectedLibraryPath': expectedAbsolutePath,
        'pathStatus': pathMatches ? 'passed' : 'failed',
        'librarySha256': librarySha256,
        'libraryBytes': libraryBytes,
        ...?architectures,
      };

      final fixtureFile = File(fixturePath);
      final subtitleFixtureFile = File(subtitleFixturePath);
      fixtureExists = fixtureFile.existsSync();
      subtitleFixtureExists = subtitleFixtureFile.existsSync();
      fixture = {
        'path': p.normalize(p.absolute(fixturePath)),
        'bytes': fixtureExists ? await fixtureFile.length() : 0,
        'sha256': fixtureExists ? await _sha256File(fixtureFile) : null,
        'subtitlePath': p.normalize(p.absolute(subtitleFixturePath)),
        'subtitleBytes': subtitleFixtureExists
            ? await subtitleFixtureFile.length()
            : 0,
        'subtitleSha256': subtitleFixtureExists
            ? await _sha256File(subtitleFixtureFile)
            : null,
      };

      subtitleAdded =
          subtitleFixtureExists &&
          await _player.addExternalSubtitle(
            p.normalize(p.absolute(subtitleFixturePath)),
          );
      await _player.seek(const Duration(seconds: 1));

      var actualPositionMs = 0.0;
      var videoWidth = 0;
      var videoHeight = 0;
      String? subtitleText;
      for (var attempt = 0; attempt < 30; attempt++) {
        actualPositionMs =
            (double.tryParse(
                  (await _player.getProperty('time-pos') ?? '').trim(),
                ) ??
                0) *
            1000;
        videoWidth =
            int.tryParse(
              (await _player.getProperty('video-params/w') ?? '').trim(),
            ) ??
            0;
        videoHeight =
            int.tryParse(
              (await _player.getProperty('video-params/h') ?? '').trim(),
            ) ??
            0;
        subtitleText = await _player.getProperty('sub-text');
        final sought =
            actualPositionMs >= 800 &&
            actualPositionMs <= 2000 &&
            actualPositionMs < _duration.inMilliseconds;
        final cueActive =
            subtitleAdded &&
            (subtitleText ?? '').contains('Dacx release smoke fixture');
        if (sought && cueActive && videoWidth > 0 && videoHeight > 0) break;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final seekPassed =
          actualPositionMs >= 800 &&
          actualPositionMs <= 2000 &&
          actualPositionMs < _duration.inMilliseconds;
      seek = {
        'status': seekPassed ? 'passed' : 'failed',
        'requestedPositionMs': 1000,
        'actualPositionMs': actualPositionMs.round(),
      };
      final cueActive =
          subtitleAdded &&
          (subtitleText ?? '').contains('Dacx release smoke fixture');
      subtitle = {
        'status': cueActive ? 'passed' : 'failed',
        'active': cueActive,
        'text': subtitleText,
        'fixtureMatch': subtitleFixtureExists,
      };

      final image = await _player.screenshot(format: 'image/png');
      final screenshotFile = File(frameScreenshotPath);
      if (image != null) {
        screenshotFile.parent.createSync(recursive: true);
        screenshotFile.writeAsBytesSync(image, flush: true);
      }
      final png = image == null ? null : _inspectPng(image);
      final screenshotMatchesVideo =
          png != null &&
          videoWidth > 0 &&
          videoHeight > 0 &&
          png['width'] == videoWidth &&
          png['height'] == videoHeight;
      final screenshotSha256 = image == null
          ? null
          : sha256.convert(image).toString();
      frame = {
        'status': screenshotMatchesVideo ? 'passed' : 'failed',
        'path': frameScreenshotPath,
        'sha256': screenshotSha256,
        'bytes': image?.length ?? 0,
        'width': png?['width'] ?? 0,
        'height': png?['height'] ?? 0,
        'sourceVideoWidth': videoWidth,
        'sourceVideoHeight': videoHeight,
      };

      final advancedRoundTrip =
          audioSet &&
          subtitleDelaySet &&
          _matchesValue(audioRead, 0.100) &&
          _matchesValue(subtitleDelayRead, -0.100);
      final passed =
          fixtureExists &&
          subtitleFixtureExists &&
          versionMatches &&
          _error == null &&
          playingAtProbeStart &&
          _duration.inMilliseconds > 0 &&
          nativeAccepted &&
          seekPassed &&
          cueActive &&
          screenshotMatchesVideo &&
          advancedRoundTrip;
      final report = <String, Object?>{
        'schema': 'dacx.e2e.desktop-playback.v2',
        'version': expectedVersion,
        'runId': runId,
        'status': passed ? 'passed' : 'failed',
        'releaseProof': passed,
        'platform': Platform.operatingSystem,
        'host': {'os': Platform.operatingSystem, 'runtime': Platform.version},
        'fixture': fixture,
        'checks': {
          'durationMs': _duration.inMilliseconds,
          'playing': playingAtProbeStart,
          'playingAtCompletion': _playing,
          'error': _error,
          'installedVersion': installed,
          'versionMatches': versionMatches,
          'nativeLibraries': nativeLibraries,
          'videoFrame': frame,
          'seek': seek,
          'subtitles': subtitle,
          'advancedPlayback': {
            'audioDelaySet': audioSet,
            'audioDelayRead': audioRead,
            'subtitleDelaySet': subtitleDelaySet,
            'subtitleDelayRead': subtitleDelayRead,
            'roundTrip': advancedRoundTrip,
          },
        },
      };
      _writeReport(report);
      _completed = true;
    } catch (error) {
      _error ??= error.toString();
      _writeReport({
        'schema': 'dacx.e2e.desktop-playback.v2',
        'version': expectedVersion,
        'runId': runId,
        'status': 'failed',
        'releaseProof': false,
        'platform': Platform.operatingSystem,
        'checks': {
          'durationMs': _duration.inMilliseconds,
          'playing': playingAtProbeStart,
          'playingAtCompletion': _playing,
          'error': _error,
          'installedVersion': installed,
          'versionMatches': versionMatches,
          'nativeLibraries': nativeLibraries,
          'videoFrame': frame,
          'seek': seek,
          'subtitles': subtitle,
          'fixture': fixture,
        },
      });
      _completed = true;
    } finally {
      await _player.setProperty('audio-delay', '0');
      await _player.setProperty('sub-delay', '0');
      _completing = false;
    }
  }

  static Future<String> _sha256File(File file) async =>
      (await sha256.bind(file.openRead()).first).toString();

  static Map<String, Object?>? _inspectPng(Uint8List bytes) {
    const signature = [137, 80, 78, 71, 13, 10, 26, 10];
    if (bytes.length < 24) return null;
    for (var index = 0; index < signature.length; index++) {
      if (bytes[index] != signature[index]) return null;
    }
    if (String.fromCharCodes(bytes.sublist(12, 16)) != 'IHDR') return null;
    final data = ByteData.sublistView(bytes);
    final width = data.getUint32(16, Endian.big);
    final height = data.getUint32(20, Endian.big);
    if (width == 0 || height == 0) return null;
    return {'width': width, 'height': height};
  }

  static Future<Map<String, Object?>> _macLibraryArchitectures(
    String libraryPath,
  ) async {
    try {
      final result = await Process.run('/usr/bin/lipo', [
        '-archs',
        libraryPath,
      ]);
      final architectures = result.exitCode == 0
          ? (result.stdout as String)
                .trim()
                .split(RegExp(r'\s+'))
                .where((value) => value.isNotEmpty)
                .toList()
          : <String>[];
      architectures.sort();
      final passed =
          result.exitCode == 0 && architectures.join(',') == 'arm64,x86_64';
      return {
        'architectures': architectures,
        'architectureCheck': {
          'status': passed ? 'passed' : 'failed',
          'tool': '/usr/bin/lipo',
        },
      };
    } catch (error) {
      return {
        'architectures': <String>[],
        'architectureCheck': {
          'status': 'failed',
          'tool': '/usr/bin/lipo',
          'error': error.toString(),
        },
      };
    }
  }

  void _writeReport(Map<String, Object?> report) {
    final output = File(reportPath);
    output.parent.createSync(recursive: true);
    final temporary = File('$reportPath.tmp-$pid');
    temporary.writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(report)}\n',
      flush: true,
    );
    if (output.existsSync()) output.deleteSync();
    temporary.renameSync(output.path);
    _lastReport = report;
  }

  static bool _matchesValue(String? value, double expected) {
    final actual = double.tryParse(value?.trim() ?? '');
    return actual != null && (actual - expected).abs() < 0.001;
  }
}
