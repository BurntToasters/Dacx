import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:dacx/app/startup_file_requests.dart';
import 'package:dacx/playback/cli_args_policy.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/instance_mode_service.dart';
import 'package:dacx/widgets/custom_title_bar.dart';

import '../support/audit9_report.dart';
import '../support/player_screen_harness.dart';

const _url = 'https://example.com/live/stream.mp3';

final report = _Beta2StartupReport();

final class _Beta2StartupReport extends Audit9Report {
  _Beta2StartupReport()
    : super(
        'startup-finding6',
        expectedIds: [for (var i = 1; i <= 7; i++) 'B2S.$i'],
      );

  @override
  String get filePrefix => 'beta2';

  @override
  String get schemaId => 'dacx.e2e.beta2.v1';
}

late Directory _tempDir;

String _touch(String name) {
  final file = File(p.join(_tempDir.path, name));
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(const []);
  return file.path;
}

/// Player whose first open waits on a gate, proving the shell does not wait.
final class _GatedPlayer extends HeadlessPlayerService {
  _GatedPlayer({this.failAfterRelease = false});

  final bool failAfterRelease;
  final Completer<void> openStarted = Completer<void>();
  final Completer<void> release = Completer<void>();

  @override
  Future<void> open(
    String filePath, {
    bool play = true,
    bool allowUnc = false,
  }) async {
    if (!openStarted.isCompleted) openStarted.complete();
    await release.future;
    if (failAfterRelease) {
      throw StateError('source probe failed after release');
    }
    await super.open(filePath, play: play, allowUnc: allowUnc);
  }
}

Future<({_GatedPlayer player, Completer<void> firstFrame})> _pumpGatedShell(
  WidgetTester tester, {
  required bool failAfterRelease,
}) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices();
  addTearDown(services.settings.dispose);
  final player = _GatedPlayer(failAfterRelease: failAfterRelease);
  final startup = StartupFileRequests.fromArgs(
    [_url],
    isWindows: false,
    newInstanceFlag: InstanceModeService.newInstanceFlag,
  );
  final firstFrame = Completer<void>();
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!firstFrame.isCompleted) firstFrame.complete();
  });
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: services.debugLog,
      updates: services.updates,
      playerService: player,
      headlessMediaSurface: true,
      initialFile: startup.initialFile,
      initialQueueFiles: startup.queueFiles,
    ),
  );
  for (var i = 0; i < 20 && !player.openStarted.isCompleted; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  return (player: player, firstFrame: firstFrame);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    _tempDir = Directory.systemTemp.createTempSync('beta2_startup_');
    PlayerScreenHarness.installChannelMocks();
  });

  tearDown(() {
    PlayerScreenHarness.uninstallChannelMocks();
    if (_tempDir.existsSync()) _tempDir.deleteSync(recursive: true);
  });

  tearDownAll(report.write);

  test('B2S.1 sanitation keeps order, colon names, URLs and the cap', () {
    final missing = p.join(_tempDir.path, 'missing-one.mp3');
    final colon = p.join(_tempDir.path, 'Show: Ep 1.mp3');
    final second = p.join(_tempDir.path, 'missing-two.mp3');
    final overflow = p.join(_tempDir.path, 'overflow.mp3');

    final sources = CliArgsPolicy.sanitize(
      [missing, _url, colon, second, overflow],
      isWindows: false,
      newInstanceFlag: InstanceModeService.newInstanceFlag,
      maxItems: 3,
    );

    expect(sources, [missing, _url, colon]);
    expect(
      CliArgsPolicy.sanitize(
        [_url, '--new-instance', '--verbose', '  ', '', '-'],
        isWindows: false,
        newInstanceFlag: InstanceModeService.newInstanceFlag,
      ),
      [_url],
    );
    report.pass('B2S.1');
  });

  test('B2S.2 unsafe arguments are rejected before any existence probe', () {
    const rejected = [
      r'\\server\share\song.mp3',
      r'"\\server\share\song.mp3"',
      '//server/share/song.mp3',
      'file://server/share/song.mp3',
      r'\\?\UNC\server\share\song.mp3',
      r'\\?\C:\song.mp3',
      r'\\.\pipe\dacx',
      '//./UNC/server/share/song.mp3',
      '//?/UNC/server/share/song.mp3',
      r'/\server/share/song.mp3',
      r'\/server\share/song.mp3',
      'bad\x00name.mp3',
      'foo:bar.mp3',
      'smb://host/song.mp3',
      'lavfi://sine',
      'https://user:pw@example.com/a.mp3',
    ];
    final probes = <String>[];

    final parsed = CliArgsPolicy.parse(
      [...rejected, InstanceModeService.newInstanceFlag, '--verbose', '  '],
      isWindows: true,
      fileExists: (path) {
        probes.add(path);
        return true;
      },
      newInstanceFlag: InstanceModeService.newInstanceFlag,
    );
    final sanitized = CliArgsPolicy.sanitize(
      rejected,
      isWindows: true,
      newInstanceFlag: InstanceModeService.newInstanceFlag,
    );

    expect(probes, isEmpty, reason: 'rejection must precede even a stat');
    expect(parsed, isEmpty);
    expect(sanitized, isEmpty);
    report.pass('B2S.2');
  });

  test('B2S.3 startup handoff is pure, ordered and empty-safe', () {
    final missing = p.join(_tempDir.path, 'gone-first.mp3');
    final second = p.join(_tempDir.path, 'gone-second.mp3');
    final third = p.join(_tempDir.path, 'gone-third.mp3');

    final requests = StartupFileRequests.fromArgs(
      [
        missing,
        _url,
        second,
        third,
        InstanceModeService.newInstanceFlag,
        '-v',
        '',
      ],
      isWindows: false,
      newInstanceFlag: InstanceModeService.newInstanceFlag,
      maxItems: 3,
    );

    expect(requests.initialFile, missing);
    expect(requests.queueFiles, [_url, second]);
    expect(requests.isEmpty, isFalse);

    for (final args in [
      <String>[],
      ['  ', InstanceModeService.newInstanceFlag, '--verbose'],
    ]) {
      final empty = StartupFileRequests.fromArgs(
        args,
        isWindows: false,
        newInstanceFlag: InstanceModeService.newInstanceFlag,
      );
      expect(empty.initialFile, isNull);
      expect(empty.queueFiles, isEmpty);
      expect(empty.isEmpty, isTrue);
    }
    report.pass('B2S.3');
  });

  test(
    'B2S.4 synchronous parse API still filters after safe sanity checks',
    () {
      final existing = _touch('one.mp3');
      final missing = p.join(_tempDir.path, 'missing.mp3');
      final probes = <String>[];

      final parsed = CliArgsPolicy.parse(
        [existing, missing, _url, 'smb://host/a.mp3'],
        isWindows: false,
        fileExists: (path) {
          probes.add(path);
          return path == existing;
        },
        newInstanceFlag: InstanceModeService.newInstanceFlag,
      );
      expect(parsed, [existing, _url]);
      expect(probes, [existing, missing]);

      final capped = CliArgsPolicy.parse(
        [missing, existing],
        isWindows: false,
        fileExists: (path) => path == existing,
        newInstanceFlag: InstanceModeService.newInstanceFlag,
        maxItems: 1,
      );
      expect(capped, [existing]);
      report.pass('B2S.4');
    },
  );

  testWidgets('B2S.5 shell is visible before a pending source load finishes', (
    tester,
  ) async {
    final shell = await _pumpGatedShell(tester, failAfterRelease: false);

    expect(shell.firstFrame.isCompleted, isTrue);
    expect(shell.player.openStarted.isCompleted, isTrue);
    expect(shell.player.release.isCompleted, isFalse);
    expect(find.byType(CustomTitleBar), findsOneWidget);
    expect(shell.player.openCalls, isEmpty);

    shell.player.release.complete();
    await tester.pumpAndSettle();
    expect(shell.player.openCalls, hasLength(1));
    expect(shell.player.openCalls.single.path, _url);
    await tester.pumpWidget(const SizedBox.shrink());
    report.pass('B2S.5');
  });

  testWidgets('B2S.6 a failed source load leaves the shell running', (
    tester,
  ) async {
    final shell = await _pumpGatedShell(tester, failAfterRelease: true);
    expect(find.byType(CustomTitleBar), findsOneWidget);

    shell.player.release.complete();
    await tester.pumpAndSettle();

    expect(find.byType(CustomTitleBar), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    report.pass('B2S.6');
  });

  testWidgets('B2S.7 disposing while a source load is pending is graceful', (
    tester,
  ) async {
    final shell = await _pumpGatedShell(tester, failAfterRelease: true);
    expect(shell.player.openStarted.isCompleted, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    shell.player.release.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.takeException(), isNull);
    report.pass('B2S.7');
  });
}
