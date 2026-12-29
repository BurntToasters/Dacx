import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/models/playable_source.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/media_session_service.dart';
import 'package:dacx/widgets/seek_slider.dart';

import '../support/audit13_report.dart';
import '../support/player_screen_harness.dart';

final report = Audit13Report(
  'seek-drag',
  expectedIds: [for (var i = 1; i <= 5; i++) 'M13.$i'],
);

const _length = Duration(minutes: 10);
const _miniSeek = Key('mini-player-seek');

class _Player extends HeadlessPlayerService {
  final seeks = <Duration>[];

  @override
  Future<void> seek(Duration position) {
    seeks.add(position);
    return super.seek(position);
  }
}

class _Rig {
  _Rig(this.tester, this.player, this.commands);

  final WidgetTester tester;
  final _Player player;
  final StreamController<MediaSessionCommand> commands;

  Finder get bar => find.byType(SeekSliderWithHover);
  Duration get shown => tester.widget<SeekSliderWithHover>(bar).position;

  Duration get miniShown => Duration(
    milliseconds: tester.widget<Slider>(find.byKey(_miniSeek)).value.round(),
  );

  Future<void> wait([int ms = 400]) async {
    for (var elapsed = 0; elapsed < ms; elapsed += 50) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> tick(Duration position) async {
    player.emitPosition(position);
    await wait(100);
  }

  /// Presses the middle of [target] and drags a little to the right.
  Future<TestGesture> drag(Finder target) async {
    final gesture = await tester.startGesture(tester.getCenter(target));
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump();
    return gesture;
  }

  Future<void> toggleFullscreen() async {
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await wait();
  }

  Future<void> toggleMiniPlayer() async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await wait(800);
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    await wait(1000);
  }
}

Future<_Rig> _play(WidgetTester tester) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices();
  final player = _Player();
  final commands = StreamController<MediaSessionCommand>.broadcast();
  addTearDown(commands.close);
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: services.debugLog,
      updates: services.updates,
      playerService: player,
      initialPlaylistSources: [
        PlayableSource.file('/audit/one.mkv'),
        PlayableSource.file('/audit/two.mkv'),
      ],
      initialPendingLoad: PlayableSource.file('/audit/one.mkv'),
      mediaSessionCommandsForTesting: commands,
    ),
  );
  final rig = _Rig(tester, player, commands);
  await rig.wait();
  player.emitDuration(_length);
  await rig.tick(const Duration(minutes: 1));
  expect(rig.shown, const Duration(minutes: 1));
  return rig;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(PlayerScreenHarness.installChannelMocks);
  tearDown(PlayerScreenHarness.uninstallChannelMocks);
  tearDownAll(report.write);

  testWidgets('M13.1 M13.4 the time runs on after the bar went away mid-drag', (
    tester,
  ) async {
    final rig = await _play(tester);
    final before = tester.element(rig.bar);
    var gesture = await rig.drag(rig.bar);
    await rig.toggleFullscreen();
    expect(before.mounted, isFalse, reason: 'fullscreen builds a new bar');
    await gesture.up();
    await rig.toggleFullscreen();
    await rig.tick(const Duration(minutes: 7));
    expect(rig.shown, const Duration(minutes: 7), reason: 'fullscreen');

    gesture = await rig.drag(rig.bar);
    await rig.toggleMiniPlayer();
    expect(find.byKey(_miniSeek), findsOneWidget);
    await gesture.up();
    await rig.tick(const Duration(minutes: 8));
    expect(rig.miniShown, const Duration(minutes: 8), reason: 'to mini player');

    gesture = await rig.drag(find.byKey(_miniSeek));
    await rig.toggleMiniPlayer();
    expect(find.byKey(_miniSeek), findsNothing);
    await gesture.up();
    await rig.tick(const Duration(minutes: 9));
    expect(rig.shown, const Duration(minutes: 9), reason: 'from mini player');
    report.pass('M13.1');

    expect(tester.takeException(), isNull);
    await rig.drag(rig.bar);
    await rig.close();
    expect(tester.takeException(), isNull, reason: 'closing mid-drag');
    report.pass('M13.4');
  });

  testWidgets('M13.2 M13.5 the next file is not held or moved by an old drag', (
    tester,
  ) async {
    final rig = await _play(tester);
    final gesture = await rig.drag(rig.bar);
    rig.commands.add(const MediaSessionCommand('next', null));
    await rig.wait();
    expect(rig.player.openCalls.last.path, '/audit/two.mkv');
    rig.player.emitDuration(_length);
    await rig.tick(const Duration(minutes: 2));
    expect(rig.shown, const Duration(minutes: 2));
    report.pass('M13.2');

    await gesture.moveBy(const Offset(40, 0));
    await rig.wait(100);
    expect(rig.shown, const Duration(minutes: 2));
    await gesture.up();
    await rig.wait(100);
    expect(rig.player.seeks, isEmpty);
    report.pass('M13.5');
    await rig.close();
  });

  testWidgets('M13.3 a normal drag follows the pointer and seeks once', (
    tester,
  ) async {
    final rig = await _play(tester);
    final gesture = await rig.drag(rig.bar);
    final dragged = rig.shown;
    expect(dragged, greaterThan(const Duration(minutes: 5)));
    await rig.tick(const Duration(minutes: 2));
    expect(rig.shown, dragged);
    expect(rig.player.seeks, isEmpty);
    await gesture.up();
    await rig.wait(100);
    expect(rig.player.seeks, [dragged]);
    await rig.tick(const Duration(minutes: 6));
    expect(rig.shown, const Duration(minutes: 6));

    // Arrow keys on a focused bar run through the same callbacks.
    rig.player.seeks.clear();
    await tester.tap(rig.bar);
    await rig.wait(100);
    expect(rig.player.seeks, hasLength(1));
    report.pass('M13.3');
    await rig.close();
  });
}
