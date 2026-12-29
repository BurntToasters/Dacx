import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:dacx/models/playable_source.dart';
import 'package:dacx/screens/player/widgets/play_queue_drawer.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/media_session_service.dart';

import '../support/audit13_report.dart';
import '../support/player_screen_harness.dart';

final report = Audit13Report(
  'queue-autoplay',
  expectedIds: [for (var i = 1; i <= 8; i++) 'M32.$i'],
);

/// Reports a stop at the start of every load, as the real engine does.
class _Player extends HeadlessPlayerService {
  Duration loadTime = Duration.zero;

  @override
  Future<void> open(
    String filePath, {
    bool play = true,
    bool allowUnc = false,
  }) async {
    emitPlaying(false);
    if (loadTime > Duration.zero) await Future<void>.delayed(loadTime);
    await super.open(filePath, play: play, allowUnc: allowUnc);
  }
}

class _Rig {
  _Rig(this.tester, this.dir, this.player, this.commands);

  final WidgetTester tester;
  final Directory dir;
  final _Player player;
  final StreamController<MediaSessionCommand> commands;

  /// Every load so far, with `|` before the ones that were loaded paused.
  List<String> get loads => [
    for (final call in player.openCalls)
      '${call.play ? '' : '|'}${p.basenameWithoutExtension(call.path)}',
  ];

  Future<void> wait([int ms = 400]) async {
    for (var elapsed = 0; elapsed < ms; elapsed += 50) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> send(String action) async {
    commands.add(MediaSessionCommand(action, null));
    await wait();
  }

  Future<void> play() async {
    await player.play();
    await wait();
  }

  Future<void> finish() async {
    player
      ..emitPlaying(false)
      ..emitCompleted(true);
    await wait();
  }

  Future<void> openDrawer() async {
    tester.state<ScaffoldState>(find.byType(Scaffold).first).openEndDrawer();
    await wait();
  }

  Finder row(int index) {
    final queue = tester
        .widget<PlayQueueDrawer>(find.byType(PlayQueueDrawer))
        .playlist;
    return find.byKey(ValueKey('queue-$index-${queue.items[index].value}'));
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    await wait(5000);
  }
}

/// Opens a queue of the files a to d; the first one is loaded.
Future<_Rig> _open(WidgetTester tester, {bool autoPlay = false}) async {
  final dir = Directory.systemTemp.createTempSync('dacx-queue-autoplay-');
  addTearDown(() => dir.deleteSync(recursive: true));
  final sources = [
    for (final name in ['a', 'b', 'c', 'd'])
      PlayableSource.file(
        (File(p.join(dir.path, '$name.mp3'))..writeAsBytesSync([0])).path,
      ),
  ];
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices(
    prefs: {'playback_auto_play': autoPlay},
  );
  final player = _Player();
  final commands = StreamController<MediaSessionCommand>.broadcast();
  addTearDown(commands.close);
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: services.debugLog,
      updates: services.updates,
      playerService: player,
      initialPlaylistSources: sources,
      initialPendingLoad: sources.first,
      mediaSessionCommandsForTesting: commands,
    ),
  );
  final rig = _Rig(tester, dir, player, commands);
  await rig.wait();
  expect(rig.loads, [autoPlay ? 'a' : '|a']);
  return rig;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(PlayerScreenHarness.installChannelMocks);
  tearDown(PlayerScreenHarness.uninstallChannelMocks);
  tearDownAll(report.write);

  testWidgets('M32.1 the queue plays through', (tester) async {
    final rig = await _open(tester);
    await rig.play();
    await rig.finish();
    await rig.finish();
    expect(rig.loads, ['|a', 'b', 'c']);
    report.pass('M32.1');
    await rig.close();
  });

  testWidgets('M32.2 Next and Previous go on playing', (tester) async {
    final rig = await _open(tester);
    await rig.play();
    await rig.send('next');
    await rig.send('previous');
    expect(rig.loads, ['|a', 'b', 'a']);
    report.pass('M32.2');
    await rig.close();
  });

  testWidgets('M32.3 Next twice in a row goes on playing', (tester) async {
    final rig = await _open(tester);
    await rig.play();
    rig.player.loadTime = const Duration(milliseconds: 200);
    rig.commands.add(const MediaSessionCommand('next', null));
    await rig.wait(100);
    await rig.send('next');
    await rig.wait();
    expect(rig.loads, ['|a', 'b', 'c']);
    report.pass('M32.3');
    await rig.close();
  });

  testWidgets('M32.4 removing the playing item goes on playing', (
    tester,
  ) async {
    final rig = await _open(tester);
    await rig.play();
    await rig.openDrawer();
    Focus.of(
      tester.element(
        find.descendant(of: rig.row(0), matching: find.byType(InkWell)).first,
      ),
    ).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await rig.wait();
    expect(rig.loads, ['|a', 'b']);
    File(p.join(rig.dir.path, 'b.mp3')).deleteSync();
    await tester.tap(find.byTooltip('Remove missing'));
    await rig.wait();
    expect(rig.loads, ['|a', 'b', 'c']);
    report.pass('M32.4');
    await rig.close();
  });

  testWidgets('M32.5 the queue plays on after a broken file', (tester) async {
    final rig = await _open(tester);
    await rig.play();
    await rig.finish();
    // The engine gives up on b.
    rig.player
      ..idleActive = 'yes'
      ..emitPlaying(false)
      ..emitEngineError('Failed to recognize file format.');
    for (var i = 0; i < 100 && rig.player.openCalls.length < 3; i++) {
      await rig.wait(50);
    }
    rig.player.idleActive = 'no';
    await rig.wait();
    expect(rig.loads, ['|a', 'b', 'c']);
    report.pass('M32.5');
    await rig.close();
  });

  testWidgets('M32.6 a file that the user picks waits for Play', (
    tester,
  ) async {
    final rig = await _open(tester);
    await rig.play();
    await rig.openDrawer();
    await tester.tap(find.text('c.mp3'));
    await rig.wait();
    expect(rig.loads, ['|a', '|c']);
    report.pass('M32.6');
    await rig.close();
  });

  testWidgets('M32.7 Next while paused or stopped stays silent', (
    tester,
  ) async {
    final rig = await _open(tester);
    await rig.send('next');
    await rig.play();
    await rig.player.pause();
    await rig.wait();
    await rig.send('next');
    expect(rig.loads, ['|a', '|b', '|c']);
    await rig.play();
    await rig.send('stop');
    await rig.send('next');
    expect(rig.loads.where((load) => !load.startsWith('|')), isEmpty);
    report.pass('M32.7');
    await rig.close();
  });

  testWidgets('M32.8 with the setting on, Next always plays', (tester) async {
    final rig = await _open(tester, autoPlay: true);
    await rig.player.pause();
    await rig.wait();
    await rig.send('next');
    await rig.finish();
    expect(rig.loads, ['a', 'b', 'c']);
    report.pass('M32.8');
    await rig.close();
  });
}
