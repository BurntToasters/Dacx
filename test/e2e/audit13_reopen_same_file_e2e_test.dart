import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:dacx/models/playable_source.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/settings_service.dart';

import '../support/audit13_report.dart';
import '../support/player_screen_harness.dart';

final report = Audit13Report(
  'reopen-same-file',
  expectedIds: [for (var i = 1; i <= 7; i++) 'M42.$i'],
);

const _historyKey = Key('recents-transport-button');
const _url = 'https://example.com/media/live.mp3';

late Directory _tempDir;

String _touch(String name) {
  final file = File(p.join(_tempDir.path, name));
  file.writeAsBytesSync(const [0]);
  return file.path;
}

Future<void> _settle(WidgetTester tester, {int steps = 10}) async {
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _pressCtrl(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
}

class _Player extends HeadlessPlayerService {
  final seeks = <Duration>[];

  @override
  Future<void> seek(Duration position) {
    seeks.add(position);
    return super.seek(position);
  }
}

class _Rig {
  _Rig(this.tester, this.player, this.settings, this.path);

  final WidgetTester tester;
  final _Player player;
  final SettingsService settings;
  final String path;

  Future<void> chooseRecent() async {
    await tester.tap(find.byKey(_historyKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey<String>(path)));
    await _settle(tester);
  }

  Future<void> reopenLast() async {
    await _pressCtrl(tester, LogicalKeyboardKey.keyR);
    await _settle(tester);
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    await settings.flushPendingWrites();
  }
}

Future<_Rig> _start(
  WidgetTester tester, {
  required String path,
  PlayableSource? source,
  bool autoPlay = true,
  bool playing = false,
  _Player? player,
}) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices(
    prefs: {
      'recent_files': jsonEncode([path]),
      'playback_auto_play': autoPlay,
    },
  );
  final service = player ?? _Player();
  final loaded = source ?? PlayableSource.file(path);
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: services.debugLog,
      updates: services.updates,
      playerService: service,
      headlessMediaSurface: true,
      initialLoadedSource: loaded,
    ),
  );
  await _settle(tester);
  service.emitDuration(const Duration(minutes: 3));
  service.emitPlaying(playing);
  await _settle(tester);
  return _Rig(tester, service, services.settings, path);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(report.write);

  setUp(() {
    _tempDir = Directory.systemTemp.createTempSync('audit13_reopen_');
    PlayerScreenHarness.installChannelMocks();
  });
  tearDown(() {
    PlayerScreenHarness.uninstallChannelMocks();
    if (_tempDir.existsSync()) _tempDir.deleteSync(recursive: true);
  });

  testWidgets('M42.1 Recents plays the paused file that is already loaded', (
    tester,
  ) async {
    final path = _touch('paused.mp3');
    final rig = await _start(tester, path: path);
    expect(find.byIcon(Icons.play_arrow), findsWidgets);
    await rig.chooseRecent();
    expect(find.byIcon(Icons.pause), findsWidgets);
    expect(rig.player.openCalls, isEmpty);
    report.pass('M42.1');
    await rig.close();
  });

  testWidgets('M42.2 Recents plays an ended file from the start', (
    tester,
  ) async {
    final path = _touch('ended.mp3');
    final rig = await _start(tester, path: path, playing: true);
    rig.player.emitPosition(const Duration(minutes: 3));
    await _settle(tester);
    rig.player.emitPlaying(false);
    rig.player.emitCompleted(true);
    await _settle(tester);
    expect(find.byIcon(Icons.play_arrow), findsWidgets);
    await rig.chooseRecent();
    expect(find.byIcon(Icons.pause), findsWidgets);
    expect(
      rig.player.seeks.isEmpty || rig.player.seeks.last == Duration.zero,
      isTrue,
    );
    report.pass('M42.2');
    await rig.close();
  });

  testWidgets('M42.3 auto-play off leaves the paused file paused', (
    tester,
  ) async {
    final path = _touch('quiet.mp3');
    final rig = await _start(tester, path: path, autoPlay: false);
    await rig.chooseRecent();
    expect(find.byIcon(Icons.play_arrow), findsWidgets);
    expect(find.byIcon(Icons.pause), findsNothing);
    expect(rig.player.openCalls, isEmpty);
    report.pass('M42.3');
    await rig.close();
  });

  testWidgets('M42.4 a playing file is not restarted from Recents', (
    tester,
  ) async {
    final path = _touch('playing.mp3');
    final rig = await _start(tester, path: path, playing: true);
    rig.player.emitPosition(const Duration(seconds: 40));
    await _settle(tester);
    await rig.chooseRecent();
    expect(find.byIcon(Icons.pause), findsWidgets);
    expect(rig.player.openCalls, isEmpty);
    expect(rig.player.seeks, isEmpty);
    report.pass('M42.4');
    await rig.close();
  });

  testWidgets('M42.5 the same file still opening is not paused or restarted', (
    tester,
  ) async {
    final path = _touch('opening.mp3');
    PlayerScreenHarness.configureDesktopViewport(tester);
    final services = await PlayerScreenHarness.createServices(
      prefs: {
        'recent_files': jsonEncode([path]),
      },
    );
    final player = _Player()..openDelay = const Duration(seconds: 2);
    await tester.pumpWidget(
      PlayerScreenHarness.wrap(
        settings: services.settings,
        debugLog: services.debugLog,
        updates: services.updates,
        playerService: player,
        headlessMediaSurface: true,
        initialPendingLoad: PlayableSource.file(path),
      ),
    );
    await _settle(tester, steps: 6);
    expect(player.openCalls, isEmpty);
    final rig = _Rig(tester, player, services.settings, path);
    await rig.reopenLast();
    expect(player.playPauseInvocations, 0);
    expect(player.openAttemptPaths.where((opened) => opened == path).length, 1);
    await tester.pump(const Duration(seconds: 2));
    await _settle(tester);
    expect(player.openCalls, hasLength(1));
    expect(find.byIcon(Icons.pause), findsWidgets);
    report.pass('M42.5');
    await rig.close();
  });

  testWidgets('M42.6 Reopen Last follows the same rules as Recents', (
    tester,
  ) async {
    final paused = _touch('reopen-paused.mp3');
    final pausedRig = await _start(tester, path: paused);
    await pausedRig.reopenLast();
    expect(find.byIcon(Icons.pause), findsWidgets);
    expect(pausedRig.player.openCalls, isEmpty);
    await pausedRig.close();

    final ended = _touch('reopen-ended.mp3');
    final endedRig = await _start(tester, path: ended, playing: true);
    endedRig.player.emitPosition(const Duration(minutes: 3));
    await _settle(tester);
    endedRig.player.emitPlaying(false);
    endedRig.player.emitCompleted(true);
    await _settle(tester);
    await endedRig.reopenLast();
    expect(find.byIcon(Icons.pause), findsWidgets);
    await endedRig.close();

    final playing = _touch('reopen-playing.mp3');
    final playingRig = await _start(tester, path: playing, playing: true);
    await playingRig.reopenLast();
    expect(find.byIcon(Icons.pause), findsWidgets);
    expect(playingRig.player.openCalls, isEmpty);
    expect(playingRig.player.seeks, isEmpty);
    await playingRig.close();

    final quiet = _touch('reopen-quiet.mp3');
    final quietRig = await _start(tester, path: quiet, autoPlay: false);
    await quietRig.reopenLast();
    expect(find.byIcon(Icons.play_arrow), findsWidgets);
    expect(find.byIcon(Icons.pause), findsNothing);
    expect(quietRig.player.openCalls, isEmpty);
    report.pass('M42.6');
    await quietRig.close();
  });

  testWidgets('M42.7 a URL in Recents follows the same rule', (tester) async {
    final paused = await _start(
      tester,
      path: _url,
      source: PlayableSource.url(_url),
    );
    await paused.chooseRecent();
    expect(find.byIcon(Icons.pause), findsWidgets);
    expect(paused.player.openCalls, isEmpty);
    await paused.close();

    final playing = await _start(
      tester,
      path: _url,
      source: PlayableSource.url(_url),
      playing: true,
    );
    await playing.chooseRecent();
    expect(find.byIcon(Icons.pause), findsWidgets);
    expect(playing.player.openCalls, isEmpty);
    report.pass('M42.7');
    await playing.close();
  });
}
