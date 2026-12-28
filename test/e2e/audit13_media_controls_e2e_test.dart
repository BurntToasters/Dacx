import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/models/playable_source.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/media_session_service.dart';

import '../support/audit13_report.dart';
import '../support/method_channel_recorder.dart';
import '../support/player_screen_harness.dart';

final report = Audit13Report(
  'media-controls',
  expectedIds: const ['M1.1', 'M1.2', 'M1.3', 'M1.4', 'M1.5'],
);

final _system = MethodChannelRecorder('run.rosie.dacx/media_session');

/// Every play state the system controls received, in order.
List<bool> _statesSent() => [
  for (final call in _system.calls)
    if (call.method == 'update')
      if ((call.arguments as Map)['playing'] case final bool playing) playing,
];

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

/// The player screen with a three-minute file that has started to play.
Future<HeadlessPlayerService> _playFile(
  WidgetTester tester, {
  Map<String, Object> prefs = const {},
}) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices(prefs: prefs);
  final player = HeadlessPlayerService();
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: services.debugLog,
      updates: services.updates,
      playerService: player,
      initialLoadedSource: PlayableSource.file('/audit/song.mp3'),
    ),
  );
  await _settle(tester);
  player.emitDuration(const Duration(minutes: 3));
  player.emitPlaying(true);
  await _settle(tester);
  player.emitPosition(const Duration(seconds: 5));
  await _settle(tester);
  return player;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(report.write);

  setUp(() {
    PlayerScreenHarness.installChannelMocks();
    MediaSessionService.debugForceNativeBridge = true;
    _system.install();
  });
  tearDown(() {
    _system.uninstall();
    MediaSessionService.debugForceNativeBridge = false;
    PlayerScreenHarness.uninstallChannelMocks();
  });

  testWidgets('M1.1 a pause reaches the system controls', (tester) async {
    final player = await _playFile(tester);
    player.emitPlaying(false);
    await _settle(tester);
    expect(_statesSent().last, isFalse);
    report.pass('M1.1');
  });

  testWidgets('M1.2 pause and resume in quick succession both arrive', (
    tester,
  ) async {
    final player = await _playFile(tester);
    _system.calls.clear();
    player.emitPlaying(false);
    await _settle(tester);
    player.emitPlaying(true);
    await _settle(tester);
    expect(_statesSent(), [false, true]);
    report.pass('M1.2');
  });

  testWidgets('M1.3 the end of a file reaches the system controls', (
    tester,
  ) async {
    final player = await _playFile(tester);
    player.emitPosition(const Duration(minutes: 3));
    await _settle(tester);
    player.emitPlaying(false);
    player.emitCompleted(true);
    await _settle(tester);
    expect(_statesSent().last, isFalse);
    report.pass('M1.3');
  });

  testWidgets('M1.4 position updates stay limited to one per 400 ms', (
    tester,
  ) async {
    final player = await _playFile(tester);
    _system.calls.clear();
    final clock = Stopwatch()..start();
    for (var i = 1; i <= 60; i++) {
      player.emitPosition(Duration(milliseconds: 5000 + i * 40));
      await tester.pump();
    }
    expect(
      _statesSent().length,
      lessThanOrEqualTo(clock.elapsedMilliseconds ~/ 400 + 1),
    );
    report.pass('M1.4');
  });

  testWidgets('M1.5 nothing is sent while system controls are off', (
    tester,
  ) async {
    final player = await _playFile(
      tester,
      prefs: const {'media_session_enabled': false},
    );
    player.emitPlaying(false);
    await _settle(tester);
    expect(_statesSent(), isEmpty);
    report.pass('M1.5');
  });
}
