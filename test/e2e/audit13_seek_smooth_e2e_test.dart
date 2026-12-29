import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/models/playable_source.dart';
import 'package:dacx/screens/player/widgets/player_bottom_dock.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/media_session_service.dart';
import 'package:dacx/widgets/seek_slider.dart';

import '../support/audit13_report.dart';
import '../support/player_screen_harness.dart';

/// Failure modes: `audit13_seek_smooth.failures.md`.
final report = Audit13Report(
  'seek-smooth',
  expectedIds: [for (var i = 1; i <= 7; i++) 'M24.$i'],
);

const _miniSeek = Key('mini-player-seek');
const _frame = Duration(microseconds: 33333);

class _Rig {
  _Rig(this.tester, this.player, this.commands);

  final WidgetTester tester;
  final HeadlessPlayerService player;
  final StreamController<MediaSessionCommand> commands;

  Finder get bar => find.byType(SeekSliderWithHover);
  Finder get slider => find.byKey(_miniSeek).evaluate().isNotEmpty
      ? find.byKey(_miniSeek)
      : find.descendant(of: bar, matching: find.byType(Slider));

  /// The position that the bar draws, in milliseconds.
  double get drawn => tester.widget<Slider>(slider).value;

  Future<void> wait([int ms = 400]) async {
    for (var elapsed = 0; elapsed < ms; elapsed += 50) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> tick(Duration position) async {
    player.emitPosition(position);
    await tester.pump(_frame);
  }

  /// Plays from [from] for [seconds] with 30 reports a second. Returns every
  /// drawn position and how often each widget type was rebuilt.
  Future<({List<double> drawn, Map<Type, int> builds})> play(
    Duration from,
    int seconds,
  ) async {
    final builds = <Type, int>{};
    final seen = <double>[];
    debugOnRebuildDirtyWidget = (element, _) {
      builds.update(
        element.widget.runtimeType,
        (n) => n + 1,
        ifAbsent: () => 1,
      );
    };
    try {
      for (var i = 1; i <= seconds * 30; i++) {
        await tick(from + _frame * i);
        seen.add(drawn);
      }
    } finally {
      debugOnRebuildDirtyWidget = null;
    }
    return (drawn: seen, builds: builds);
  }
}

double _largestStep(List<double> values) {
  var largest = 0.0;
  for (var i = 1; i < values.length; i++) {
    final step = values[i] - values[i - 1];
    expect(step, greaterThanOrEqualTo(0), reason: 'the bar moved back');
    if (step > largest) largest = step;
  }
  return largest;
}

Future<_Rig> _open(WidgetTester tester, Duration length) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices();
  final player = HeadlessPlayerService();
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
  player.emitDuration(length);
  await rig.tick(const Duration(minutes: 1));
  await rig.wait();
  return rig;
}

Future<void> _close(_Rig rig) async {
  await rig.tester.pumpWidget(const SizedBox());
  await rig.wait(1000);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(PlayerScreenHarness.installChannelMocks);
  tearDown(PlayerScreenHarness.uninstallChannelMocks);
  tearDownAll(report.write);

  const song = Duration(minutes: 3);
  const minute = Duration(minutes: 1);

  testWidgets('M24.1 M24.2 M24.7 a song moves the bar, not the screen', (
    tester,
  ) async {
    final rig = await _open(tester, song);
    final width = tester.getSize(rig.slider).width;
    final played = await rig.play(minute, 5);
    // No step is wider than two pixels.
    expect(
      _largestStep(played.drawn) / song.inMilliseconds * width,
      lessThan(2),
    );
    expect(played.drawn.last, closeTo(65000, 200));
    report.pass('M24.1');
    expect(played.builds[PlayerBottomDock] ?? 0, lessThanOrEqualTo(6));
    report.pass('M24.2');

    await rig.tick(const Duration(minutes: 1, seconds: 5, milliseconds: 990));
    expect(find.text('01:05'), findsOneWidget);
    final semantics = tester.widget<SeekSliderWithHover>(rig.bar).position;
    expect(semantics.inSeconds, 65);
    await rig.tick(const Duration(minutes: 1, seconds: 6));
    expect(find.text('01:06'), findsOneWidget);
    expect(played.builds[SeekSliderWithHover] ?? 0, lessThanOrEqualTo(6));
    report.pass('M24.7');
    await _close(rig);
  });

  testWidgets('M24.3 a long film draws the bar once a second', (tester) async {
    final rig = await _open(tester, const Duration(hours: 2));
    final played = await rig.play(minute, 5);
    expect(played.drawn.toSet().length, lessThanOrEqualTo(6));
    expect(played.drawn.last, closeTo(65000, 1001));
    report.pass('M24.3');
    await _close(rig);
  });

  testWidgets('M24.4 M24.5 drags, seeks and the next file', (tester) async {
    final rig = await _open(tester, song);
    final gesture = await tester.startGesture(tester.getCenter(rig.slider));
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump();
    final first = rig.drawn;
    expect(first, greaterThan(90000));
    await rig.tick(const Duration(minutes: 1, seconds: 1));
    expect(rig.drawn, first);
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump();
    expect(rig.drawn, greaterThan(first));
    await gesture.up();
    report.pass('M24.4');

    await rig.tick(const Duration(seconds: 20));
    expect(rig.drawn, 20000);
    await rig.tick(const Duration(minutes: 2));
    expect(rig.drawn, 120000);
    rig.commands.add(const MediaSessionCommand('next', null));
    await rig.wait();
    rig.player.emitDuration(song);
    await rig.wait(100);
    expect(rig.drawn, 0);
    report.pass('M24.5');
    await _close(rig);
  });

  testWidgets('M24.6 the mini player bar moves too', (tester) async {
    final rig = await _open(tester, song);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await rig.wait(800);
    expect(find.byKey(_miniSeek), findsOneWidget);
    final width = tester.getSize(rig.slider).width;
    final played = await rig.play(minute, 3);
    expect(
      _largestStep(played.drawn) / song.inMilliseconds * width,
      lessThan(2),
    );
    expect(played.drawn.last, closeTo(63000, 200));
    report.pass('M24.6');
    await _close(rig);
  });
}
