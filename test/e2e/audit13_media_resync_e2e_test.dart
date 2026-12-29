import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/models/playable_source.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/media_session_service.dart';
import 'package:dacx/services/settings_service.dart';

import '../support/audit13_report.dart';
import '../support/method_channel_recorder.dart';
import '../support/player_screen_harness.dart';

/// M16.6 is native macOS code, so it is not in this report.
final report = Audit13Report(
  'media-resync',
  expectedIds: [for (var i = 1; i <= 5; i++) 'M16.$i'],
);

final _system = MethodChannelRecorder('run.rosie.dacx/media_session');

/// What the system would show: every update merged in order. Turning the
/// controls off, or a clear, drops everything.
Map<String, Object?> _shown() {
  final shown = <String, Object?>{};
  for (final call in _system.calls) {
    if (call.method == 'clear') shown.clear();
    if (call.method == 'update') {
      shown.addAll((call.arguments as Map).cast<String, Object?>());
    }
  }
  return shown;
}

class _Rig {
  _Rig(this.tester, this.player, this.settings, this.commands);

  final WidgetTester tester;
  final HeadlessPlayerService player;
  final SettingsService settings;
  final StreamController<MediaSessionCommand> commands;

  Future<void> wait([int ms = 500]) async {
    for (var elapsed = 0; elapsed < ms; elapsed += 50) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> setControls(bool on) async {
    settings.mediaSessionEnabled = on;
    await wait();
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    await wait(1000);
  }
}

Future<_Rig> _start(
  WidgetTester tester, {
  bool withFile = true,
  Map<String, Object> prefs = const {},
}) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices(prefs: prefs);
  final player = HeadlessPlayerService();
  final commands = StreamController<MediaSessionCommand>.broadcast();
  addTearDown(commands.close);
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: services.debugLog,
      updates: services.updates,
      playerService: player,
      initialLoadedSource: withFile
          ? PlayableSource.file('/audit/song.mp3')
          : null,
      mediaSessionCommandsForTesting: commands,
    ),
  );
  final rig = _Rig(tester, player, services.settings, commands);
  await rig.wait();
  if (withFile) {
    player.emitDuration(const Duration(minutes: 3));
    player.emitPlaying(true);
    player.emitPosition(const Duration(seconds: 50));
    await rig.wait();
  }
  return rig;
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

  testWidgets('M16.1 M16.2 controls turned on mid-track show the track', (
    tester,
  ) async {
    final rig = await _start(tester);
    await rig.setControls(false);
    expect(_shown(), isEmpty);
    await rig.setControls(true);
    expect(_shown(), containsPair('title', 'song.mp3'));
    expect(_shown(), containsPair('durationMs', 180000));
    report.pass('M16.1');
    expect(_shown(), containsPair('playing', true));
    expect(_shown(), containsPair('positionMs', 50000));

    await rig.setControls(false);
    rig.player.emitPlaying(false);
    await rig.wait();
    await rig.setControls(true);
    expect(_shown(), containsPair('title', 'song.mp3'));
    expect(_shown(), containsPair('playing', false));
    report.pass('M16.2');
    await rig.close();
  });

  testWidgets('M16.3 loop, shuffle, volume and speed are sent at the start', (
    tester,
  ) async {
    final expected = {
      'loop': 'loop',
      'shuffle': true,
      'volume': closeTo(0.4, 0.001),
      'rate': 1.5,
    };
    void expectModes(String when) {
      for (final MapEntry(:key, :value) in expected.entries) {
        expect(_shown(), containsPair(key, value), reason: '$key, $when');
      }
    }

    final rig = await _start(tester, withFile: false);
    rig.settings
      ..loopMode = LoopMode.loop
      ..playlistShuffle = true
      ..speed = 1.5
      ..volume = 40;
    await rig.player.setVolume(40);
    await rig.wait();
    final prefs = {
      'playback_loop_mode': 'loop',
      'playlist_shuffle': true,
      'playback_speed': 1.5,
      'playback_volume': 40.0,
    };
    await rig.setControls(false);
    await rig.setControls(true);
    expectModes('after turning on');
    await rig.close();

    _system.calls.clear();
    final second = await _start(tester, withFile: false, prefs: prefs);
    expect(second.settings.speed, 1.5);
    expect(second.settings.volume, 40);
    expectModes('after the start');
    report.pass('M16.3');
    await second.close();
  });

  testWidgets('M16.4 "play" with nothing loaded does nothing', (tester) async {
    final rig = await _start(tester, withFile: false);
    for (final action in ['play', 'toggle']) {
      rig.commands.add(MediaSessionCommand(action, null));
      await rig.wait();
      expect(find.byTooltip('Pause'), findsNothing, reason: action);
      expect(rig.player.playPauseInvocations, 0, reason: action);
    }
    expect(_shown()['playing'], isNot(true));
    await rig.close();

    final playing = await _start(tester);
    playing.commands.add(const MediaSessionCommand('toggle', null));
    await playing.wait();
    expect(playing.player.playPauseInvocations, 1);
    playing.commands.add(const MediaSessionCommand('play', null));
    await playing.wait();
    expect(find.byTooltip('Pause'), findsOneWidget);
    report.pass('M16.4');
    await playing.close();
  });

  testWidgets('M16.5 controls turned on without a file stay empty', (
    tester,
  ) async {
    final rig = await _start(tester, withFile: false);
    await rig.setControls(false);
    await rig.setControls(true);
    expect(_shown().keys, isNot(contains('title')));
    expect(_shown().keys, isNot(contains('playing')));
    report.pass('M16.5');
    await rig.close();
  });
}
