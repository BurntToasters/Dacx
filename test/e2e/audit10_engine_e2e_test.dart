import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/models/playable_source.dart';
import 'package:dacx/services/debug_log_service.dart';
import 'package:dacx/services/headless_player_service.dart';

import '../support/audit10_report.dart';
import '../support/player_screen_harness.dart';

const _openFailed = 'Could not open file. Try another file.';
const _streamFailed = 'Could not play this stream.';
const _nextTooltip = 'Next Track (Shift+N)';
const _stopTooltip = 'Stop';
const _bufferingLabel = 'Buffering';
const _loopAllPrefs = {'playback_loop_mode': 'loop'};

final _fileA = PlayableSource.file('/media/a.mp3');
final _fileB = PlayableSource.file('/media/b.mp3');
final _fileC = PlayableSource.file('/media/c.mp3');
final _urlSource = PlayableSource.url('https://example.com/live.m3u8');

class _HeldProbePlayer extends HeadlessPlayerService {
  final idleReads = <Completer<String?>>[];
  bool holdIdleReads = false;

  @override
  Future<String?> getProperty(String name) {
    if (name != 'idle-active') return super.getProperty(name);
    final read = Completer<String?>();
    idleReads.add(read);
    if (!holdIdleReads) read.complete(idleActive);
    return read.future;
  }
}

class EngineRig {
  EngineRig(this.player, this.debugLog);

  final HeadlessPlayerService player;
  final DebugLogService debugLog;

  List<String> get openPaths =>
      player.openCalls.map((call) => call.path).toList();

  int count(String event) =>
      debugLog.entries.where((entry) => entry.event == event).length;

  List<String?> messages(String event) => debugLog.entries
      .where((entry) => entry.event == event)
      .map((entry) => entry.message)
      .toList();
}

Future<void> pumpFor(WidgetTester tester, int ms) async {
  for (var elapsed = 0; elapsed < ms; elapsed += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Pumps for [ms] and returns each distinct snackbar text seen meanwhile.
Future<List<String>> collectTexts(WidgetTester tester, {int ms = 1000}) async {
  final seen = <String>[];
  for (var elapsed = 0; elapsed < ms; elapsed += 50) {
    final texts = find.descendant(
      of: find.byType(SnackBar),
      matching: find.byType(Text),
    );
    for (final element in texts.evaluate()) {
      final data = (element.widget as Text).data;
      if (data != null && !seen.contains(data)) seen.add(data);
    }
    await tester.pump(const Duration(milliseconds: 50));
  }
  return seen;
}

Future<EngineRig> pumpScreen(
  WidgetTester tester, {
  required HeadlessPlayerService player,
  PlayableSource? pending,
  List<PlayableSource>? playlist,
  Map<String, Object> prefs = const {},
}) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices(prefs: prefs);
  final debugLog = DebugLogService(isEnabled: () => true);
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: debugLog,
      updates: services.updates,
      playerService: player,
      initialPlaylistSources: playlist,
      initialPendingLoad: pending,
    ),
  );
  await pumpFor(tester, 400);
  return EngineRig(player, debugLog);
}

Finder _spinner() => find.byType(CircularProgressIndicator);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final report = Audit10Report(
    'engine',
    expectedIds: const [
      'M1.1',
      'M1.2',
      'M1.3',
      'M1.4',
      'M1.5',
      'M1.6',
      'M1.7',
      'M1.8',
      'M1.9',
      'M1.11',
      'M1.12',
      'M1.13',
      'M1.14',
      'M1.15',
      'M1.16',
      'M1.17',
      'M8.1',
      'M8.2',
      'M8.3',
      'M8.4',
    ],
  );
  tearDownAll(report.write);

  setUp(PlayerScreenHarness.installChannelMocks);
  tearDown(PlayerScreenHarness.uninstallChannelMocks);

  group('Finding 1: engine errors', () {
    testWidgets('M1.15 nonfatal probe rearms for a later fatal burst', (
      tester,
    ) async {
      final player = _HeldProbePlayer();
      final rig = await pumpScreen(tester, player: player, pending: _fileA);
      player.emitEngineError('recoverable packet error');
      await pumpFor(tester, 500);
      expect(player.idleReads.length, 1);
      expect(rig.count('engine_load_failed'), 0);

      player.idleActive = 'yes';
      player.emitEngineError('fatal decoder error');
      player.emitEngineError('fatal decoder error repeated');
      final texts = await collectTexts(tester);

      expect(texts, [_openFailed]);
      expect(player.idleReads.length, 2);
      expect(player.stopCount, 1);
      expect(rig.count('engine_load_failed'), 1);
      report.pass('M1.15');
    });

    testWidgets('M1.16 an outstanding probe coalesces then rearms', (
      tester,
    ) async {
      final player = _HeldProbePlayer()..holdIdleReads = true;
      final rig = await pumpScreen(tester, player: player, pending: _fileA);
      player.emitEngineError('recoverable error');
      await pumpFor(tester, 400);
      expect(player.idleReads.length, 1);
      player.emitEngineError('same burst while idle read waits');
      await pumpFor(tester, 400);
      expect(player.idleReads.length, 1);
      player.idleReads[0].complete('no');
      await tester.pump();

      player.emitEngineError('later fatal error');
      await pumpFor(tester, 400);
      expect(player.idleReads.length, 2);
      player.emitEngineError('duplicate while fatal read waits');
      await pumpFor(tester, 400);
      expect(player.idleReads.length, 2);
      player.idleReads[1].complete('yes');
      await collectTexts(tester);

      expect(rig.count('engine_load_failed'), 1);
      expect(player.stopCount, 1);
      report.pass('M1.16');
    });

    testWidgets('M1.17 a stale probe cannot rearm or classify a newer probe', (
      tester,
    ) async {
      final player = _HeldProbePlayer()..holdIdleReads = true;
      final rig = await pumpScreen(
        tester,
        player: player,
        pending: _fileA,
        playlist: [_fileA, _fileB],
      );
      player.emitDuration(const Duration(seconds: 30));
      player.emitPosition(const Duration(seconds: 29));
      await tester.pump();
      player.emitEngineError('old near-end error');
      await pumpFor(tester, 400);
      expect(player.idleReads.length, 1);

      await tester.tap(find.byTooltip(_nextTooltip));
      await pumpFor(tester, 100);
      player.emitEngineError('new fatal error');
      await pumpFor(tester, 400);
      expect(player.idleReads.length, 2);
      // Finish the stale read while the newer read is already in flight:
      // clearing the newer latch here would allow a duplicate idle read.
      player.idleReads[0].complete('yes');
      await tester.pump();
      player.emitEngineError('same new burst');
      await pumpFor(tester, 400);
      expect(player.idleReads.length, 2);
      player.idleReads[1].complete('no');
      await tester.pump();
      expect(rig.count('engine_load_failed'), 0);
      expect(player.stopCount, 0);

      player.emitEngineError('new later fatal burst');
      await pumpFor(tester, 400);
      expect(player.idleReads.length, 3);
      player.idleReads[2].complete('yes');
      await collectTexts(tester);

      expect(rig.openPaths, [_fileA.value, _fileB.value]);
      expect(rig.count('engine_load_failed'), 1);
      expect(player.stopCount, 1);
      report.pass('M1.17');
    });

    testWidgets('M1.1 the engine error text reaches the debug log', (
      tester,
    ) async {
      final player = HeadlessPlayerService();
      final rig = await pumpScreen(tester, player: player, pending: _fileA);

      player.emitEngineError('Failed to recognize file format.');
      await pumpFor(tester, 500);

      expect(rig.messages('engine_error'), [
        'Failed to recognize file format.',
      ]);
      report.pass('M1.1');
    });

    testWidgets('M1.2 an engine error while not idle is only logged', (
      tester,
    ) async {
      final player = HeadlessPlayerService();
      final rig = await pumpScreen(tester, player: player, pending: _fileA);

      player.emitEngineError('demux: recoverable packet error');
      final texts = await collectTexts(tester);

      expect(texts, isEmpty);
      expect(player.openCalls.single.path, _fileA.value);
      expect(rig.player.stopCount, 0);
      expect(rig.count('engine_error'), 1);
      expect(rig.count('engine_load_failed'), 0);
      report.pass('M1.2');
    });

    testWidgets('M1.3 an idle engine after an error shows one message and '
        'clears the source', (tester) async {
      final player = HeadlessPlayerService()..idleActive = 'yes';
      final rig = await pumpScreen(tester, player: player, pending: _fileA);

      player.emitEngineError('Failed to recognize file format.');
      final texts = await collectTexts(tester);

      expect(texts, [_openFailed]);
      expect(rig.player.stopCount, 1);
      report.pass('M1.3');
    });

    testWidgets('M1.4 a burst of errors for one load shows one message', (
      tester,
    ) async {
      final player = HeadlessPlayerService()..idleActive = 'yes';
      final rig = await pumpScreen(tester, player: player, pending: _fileA);

      player.emitEngineError('error one');
      player.emitEngineError('error two');
      player.emitEngineError('error three');
      final texts = await collectTexts(tester);

      expect(texts, [_openFailed]);
      expect(rig.count('engine_error'), 3);
      expect(rig.count('engine_load_failed'), 1);
      report.pass('M1.4');
    });

    testWidgets('M1.5 an error from an earlier load does not touch a newer '
        'source', (tester) async {
      final player = HeadlessPlayerService();
      final rig = await pumpScreen(
        tester,
        player: player,
        pending: _fileA,
        playlist: [_fileA, _fileB],
      );
      player.idleActive = 'yes';

      player.emitEngineError('stale error from the first file');
      // Load the next item before the settle probe runs.
      await tester.tap(find.byTooltip(_nextTooltip));
      final texts = await collectTexts(tester, ms: 1200);

      expect(texts, isEmpty);
      expect(rig.openPaths.last, _fileB.value);
      expect(rig.player.stopCount, 0);
      expect(rig.count('engine_load_failed'), 0);
      report.pass('M1.5');
    });

    testWidgets('M1.6 an error with no current source shows nothing', (
      tester,
    ) async {
      final player = HeadlessPlayerService()..idleActive = 'yes';
      final rig = await pumpScreen(tester, player: player);

      player.emitEngineError('late error after stop');
      final texts = await collectTexts(tester);

      expect(texts, isEmpty);
      expect(rig.player.openCalls, isEmpty);
      expect(rig.count('engine_load_failed'), 0);
      report.pass('M1.6');
    });

    testWidgets('M1.6 an error during a user stop shows nothing', (
      tester,
    ) async {
      final player = HeadlessPlayerService()..idleActive = 'yes';
      final rig = await pumpScreen(tester, player: player, pending: _fileA);

      player.emitEngineError('error while stopping');
      await tester.tap(find.byTooltip(_stopTooltip));
      final texts = await collectTexts(tester, ms: 1200);

      expect(texts, isEmpty);
      expect(rig.player.stopCount, 1);
      expect(rig.count('engine_load_failed'), 0);
      report.pass('M1.6');
    });

    testWidgets('M1.7 a failed URL shows the stream message', (tester) async {
      final player = HeadlessPlayerService()..idleActive = 'yes';
      await pumpScreen(tester, player: player, pending: _urlSource);

      player.emitEngineError('HTTP 404 Not Found');
      final texts = await collectTexts(tester);

      expect(texts, [_streamFailed]);
      report.pass('M1.7');
    });

    testWidgets('M1.8 a later playable item plays after an engine failure', (
      tester,
    ) async {
      final player = HeadlessPlayerService()..idleActive = 'yes';
      final rig = await pumpScreen(
        tester,
        player: player,
        pending: _fileA,
        playlist: [_fileA, _fileB],
      );
      player.emitEngineError('Failed to recognize file format.');
      final texts = await collectTexts(tester, ms: 1000);

      expect(texts, [_openFailed]);
      expect(rig.openPaths, [_fileA.value, _fileB.value]);
      expect(rig.player.stopCount, 0);
      report.pass('M1.8');
    });

    testWidgets('M1.9 loop-all with every item failing stops after one lap', (
      tester,
    ) async {
      final player = HeadlessPlayerService()..idleActive = 'yes';
      final rig = await pumpScreen(
        tester,
        player: player,
        pending: _fileA,
        playlist: [_fileA, _fileB, _fileC],
        prefs: _loopAllPrefs,
      );

      for (var i = 0; i < 5; i++) {
        player.emitEngineError('Failed to recognize file format.');
        await pumpFor(tester, 500);
      }

      expect(rig.openPaths, [_fileA.value, _fileB.value, _fileC.value]);
      expect(rig.player.stopCount, 1);
      report.pass('M1.9');
    });

    testWidgets('M1.11 an error followed by completed is a normal end', (
      tester,
    ) async {
      final player = HeadlessPlayerService()..idleActive = 'yes';
      final rig = await pumpScreen(tester, player: player, pending: _fileA);
      player.emitDuration(const Duration(seconds: 30));
      player.emitPosition(const Duration(seconds: 10));
      await pumpFor(tester, 100);

      player.emitEngineError('ad: decoding error at end of stream');
      player.emitCompleted(true);
      final texts = await collectTexts(tester);

      expect(texts, isEmpty);
      expect(rig.player.stopCount, 0);
      expect(rig.openPaths, [_fileA.value]);
      expect(rig.count('engine_load_failed'), 0);
      report.pass('M1.11');
    });

    testWidgets('M1.12 an error in the last 1.5 s of a file is not a failure', (
      tester,
    ) async {
      final player = HeadlessPlayerService()..idleActive = 'yes';
      final rig = await pumpScreen(tester, player: player, pending: _fileA);
      player.emitDuration(const Duration(seconds: 30));
      player.emitPosition(const Duration(milliseconds: 29000));
      await pumpFor(tester, 100);

      player.emitEngineError('ad: decoding error at end of stream');
      final texts = await collectTexts(tester);

      expect(texts, isEmpty);
      expect(rig.player.stopCount, 0);
      expect(rig.count('engine_load_failed'), 0);
      report.pass('M1.12');
    });

    testWidgets('M1.13 an error far from the end still fails the load', (
      tester,
    ) async {
      final player = HeadlessPlayerService()..idleActive = 'yes';
      final rig = await pumpScreen(tester, player: player, pending: _fileA);
      player.emitDuration(const Duration(seconds: 30));
      player.emitPosition(const Duration(seconds: 10));
      await pumpFor(tester, 100);

      player.emitEngineError('vd: fatal decoder error');
      final texts = await collectTexts(tester);

      expect(texts, [_openFailed]);
      expect(rig.player.stopCount, 1);
      report.pass('M1.13');
    });

    testWidgets('M1.14 a stream that dies with no known duration still fails', (
      tester,
    ) async {
      final player = HeadlessPlayerService()..idleActive = 'yes';
      await pumpScreen(tester, player: player, pending: _urlSource);
      player.emitPosition(const Duration(seconds: 40));
      await pumpFor(tester, 100);

      player.emitEngineError('stream: connection reset by peer');
      final texts = await collectTexts(tester);

      expect(texts, [_streamFailed]);
      report.pass('M1.14');
    });
  });

  group('Finding 8: buffering', () {
    testWidgets('M8.1 buffering on a URL shows the indicator after 400 ms', (
      tester,
    ) async {
      final player = HeadlessPlayerService();
      await pumpScreen(tester, player: player, pending: _urlSource);

      player.emitBuffering(true);
      await pumpFor(tester, 350);
      expect(_spinner(), findsNothing);
      await pumpFor(tester, 200);
      expect(_spinner(), findsOneWidget);
      report.pass('M8.1');
    });

    testWidgets('M8.2 a local file never shows the indicator', (tester) async {
      final player = HeadlessPlayerService();
      await pumpScreen(tester, player: player, pending: _fileA);

      player.emitBuffering(true);
      await pumpFor(tester, 1000);
      expect(_spinner(), findsNothing);
      report.pass('M8.2');
    });

    testWidgets('M8.2 buffering shorter than 400 ms shows nothing', (
      tester,
    ) async {
      final player = HeadlessPlayerService();
      await pumpScreen(tester, player: player, pending: _urlSource);

      player.emitBuffering(true);
      await pumpFor(tester, 200);
      player.emitBuffering(false);
      await pumpFor(tester, 600);
      expect(_spinner(), findsNothing);
      report.pass('M8.2');
    });

    testWidgets('M8.3 the indicator hides when buffering ends', (tester) async {
      final player = HeadlessPlayerService();
      await pumpScreen(tester, player: player, pending: _urlSource);

      player.emitBuffering(true);
      await pumpFor(tester, 500);
      expect(_spinner(), findsOneWidget);
      player.emitBuffering(false);
      await pumpFor(tester, 50);
      expect(_spinner(), findsNothing);
      report.pass('M8.3');
    });

    testWidgets('M8.3 the indicator hides on stop', (tester) async {
      final player = HeadlessPlayerService();
      await pumpScreen(tester, player: player, pending: _urlSource);

      player.emitBuffering(true);
      await pumpFor(tester, 500);
      expect(_spinner(), findsOneWidget);
      await tester.tap(find.byTooltip(_stopTooltip));
      await pumpFor(tester, 200);
      expect(_spinner(), findsNothing);
      report.pass('M8.3');
    });

    testWidgets('M8.3 the indicator hides on a new load', (tester) async {
      final player = HeadlessPlayerService();
      await pumpScreen(
        tester,
        player: player,
        pending: _urlSource,
        playlist: [_urlSource, _fileA],
      );

      player.emitBuffering(true);
      await pumpFor(tester, 500);
      expect(_spinner(), findsOneWidget);
      await tester.tap(find.byTooltip(_nextTooltip));
      await pumpFor(tester, 500);
      expect(_spinner(), findsNothing);
      report.pass('M8.3');
    });

    testWidgets('M8.4 the indicator has a label and passes taps through', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final player = HeadlessPlayerService();
      await pumpScreen(tester, player: player, pending: _urlSource);

      player.emitBuffering(true);
      await pumpFor(tester, 500);
      expect(find.bySemanticsLabel(_bufferingLabel), findsOneWidget);

      // IgnorePointer makes the spinner itself untappable; the tap must
      // reach the surface underneath, so the miss warning is expected.
      await tester.tap(_spinner(), warnIfMissed: false);
      await pumpFor(tester, 500);
      expect(player.playPauseInvocations, 1);
      semantics.dispose();
      report.pass('M8.4');
    });
  });
}
