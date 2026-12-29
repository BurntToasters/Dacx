import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/models/playable_source.dart';
import 'package:dacx/screens/player_screen.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/media_session_service.dart';
import 'package:dacx/services/player_remote.dart';
import 'package:dacx/services/settings_service.dart';
import 'package:dacx/theme/window_visuals.dart';

import '../support/audit13_report.dart';
import '../support/player_screen_harness.dart';

final report = Audit13Report(
  'hidden-window',
  expectedIds: [for (var i = 1; i <= 6; i++) 'M41.$i'],
);

final _one = PlayableSource.file('/audit/One.mp3');
final _two = PlayableSource.file('/audit/Two.mp3');

List<String> _titles() => [
  for (final call in PlayerScreenHarness.windowManagerCalls)
    if (call.method == 'setTitle')
      (call.arguments as Map<Object?, Object?>)['title']! as String,
];

/// Lets stream and command work finish without drawing a frame.
Future<void> _idle(WidgetTester tester) async {
  await tester.idle();
  await tester.idle();
}

class _Rig {
  _Rig(this.tester, this.player, this.settings, this.remote, this.commands);

  final WidgetTester tester;
  final HeadlessPlayerService player;
  final SettingsService settings;
  final PlayerRemote remote;
  final StreamController<MediaSessionCommand> commands;
  int trayUpdates = 0;

  Future<void> hide() async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await _idle(tester);
  }

  Future<void> show() async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
  }

  Future<void> close() async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    await settings.flushPendingWrites();
    remote.dispose();
  }
}

Future<_Rig> _start(WidgetTester tester) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices();
  final player = HeadlessPlayerService();
  final remote = PlayerRemote();
  final commands = StreamController<MediaSessionCommand>.broadcast();
  addTearDown(commands.close);
  final scheme = ColorScheme.fromSeed(seedColor: Colors.blueGrey);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData(
        colorScheme: scheme,
        useMaterial3: true,
        extensions: [
          WindowVisuals.fromScheme(scheme, blurEnabled: false, blurStrength: 0),
        ],
      ),
      home: PlayerScreen(
        settings: services.settings,
        debugLog: services.debugLog,
        updateService: services.updates,
        playerService: player,
        headlessMediaSurface: true,
        initialPlaylistSources: [_one, _two],
        initialPendingLoad: _one,
        playerRemote: remote,
        mediaSessionCommandsForTesting: commands,
      ),
    ),
  );
  for (var i = 0; i < 16; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  player.emitDuration(const Duration(minutes: 3));
  await player.play();
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  final rig = _Rig(tester, player, services.settings, remote, commands);
  remote.addListener(() => rig.trayUpdates++);
  return rig;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(report.write);

  setUp(PlayerScreenHarness.installChannelMocks);
  tearDown(PlayerScreenHarness.uninstallChannelMocks);

  testWidgets('M41.1 hidden Pause from the tray updates the tray', (
    tester,
  ) async {
    final rig = await _start(tester);
    expect(rig.remote.value.isPlaying, isTrue);
    await rig.hide();
    await rig.remote.playPause();
    await _idle(tester);
    expect(rig.remote.value.isPlaying, isFalse);
    report.pass('M41.1');
    await rig.close();
  });

  testWidgets('M41.2 hidden volume, loop, rate and shuffle apply', (
    tester,
  ) async {
    final rig = await _start(tester);
    await rig.hide();
    rig.commands.add(const MediaSessionCommand('volume', null, value: 0.3));
    rig.commands.add(const MediaSessionCommand('loop', null, value: 2));
    rig.commands.add(const MediaSessionCommand('rate', null, value: 1.5));
    rig.commands.add(const MediaSessionCommand('shuffle', null, value: 1));
    await _idle(tester);
    expect(rig.settings.volume, closeTo(30, 0.001));
    expect(rig.settings.loopMode, LoopMode.loop);
    expect(rig.settings.speed, 1.5);
    expect(rig.settings.playlistShuffle, isTrue);
    report.pass('M41.2');
    await rig.close();
  });

  testWidgets('M41.3 hidden track change updates the window title', (
    tester,
  ) async {
    final rig = await _start(tester);
    expect(_titles().last, 'One - Dacx');
    await rig.hide();
    await rig.remote.next();
    await _idle(tester);
    expect(_titles().last, 'Two - Dacx');
    report.pass('M41.3');
    await rig.close();
  });

  testWidgets('M41.4 paused and still, a volume command applies at once', (
    tester,
  ) async {
    final rig = await _start(tester);
    await rig.player.pause();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    rig.commands.add(const MediaSessionCommand('volume', null, value: 0.9));
    await _idle(tester);
    expect(rig.settings.volume, closeTo(90, 0.001));
    report.pass('M41.4');
    await rig.close();
  });

  testWidgets('M41.5 unchanged tray and title are not sent again', (
    tester,
  ) async {
    final rig = await _start(tester);
    final titles = _titles().length;
    final tray = rig.trayUpdates;
    rig.player.emitPosition(const Duration(seconds: 5));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(_titles().length, titles);
    expect(rig.trayUpdates, tray);
    report.pass('M41.5');
    await rig.close();
  });

  testWidgets('M41.6 hidden track change updates the tray title', (
    tester,
  ) async {
    final rig = await _start(tester);
    expect(rig.remote.value.title, 'One');
    await rig.hide();
    await rig.remote.next();
    await _idle(tester);
    expect(rig.remote.value.title, 'Two');
    report.pass('M41.6');
    await rig.close();
  });
}
