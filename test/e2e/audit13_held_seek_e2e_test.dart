import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/models/playable_source.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/widgets/seek_slider.dart';

import '../support/audit13_report.dart';
import '../support/player_screen_harness.dart';

/// Failure modes: `audit13_held_seek.failures.md`.
final report = Audit13Report(
  'held-seek',
  expectedIds: [for (var i = 1; i <= 7; i++) 'M26.$i'],
);

/// Reports a seek only when the test says so, as a busy engine does.
class _SlowPlayer extends HeadlessPlayerService {
  final List<Duration> seeks = [];

  @override
  Future<void> seek(Duration position) async => seeks.add(position);
}

const _step = Duration(seconds: 5);
const _start = Duration(minutes: 1);
const _length = Duration(minutes: 3);

Future<_SlowPlayer> _open(WidgetTester tester) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices();
  final player = _SlowPlayer();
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
    ),
  );
  await tester.pump(const Duration(milliseconds: 400));
  player.emitDuration(_length);
  await _at(tester, player, _start);
  player.seeks.clear();
  return player;
}

Future<void> _at(
  WidgetTester tester,
  _SlowPlayer player,
  Duration position,
) async {
  player.emitPosition(position);
  await tester.pump(const Duration(milliseconds: 10));
}

/// Holds [key] until it repeated [times] times. Runs [between] after each.
Future<void> _hold(
  WidgetTester tester,
  LogicalKeyboardKey key,
  int times, {
  Future<void> Function(int i)? between,
}) async {
  await tester.sendKeyDownEvent(key);
  for (var i = 1; i < times; i++) {
    await between?.call(i);
    await tester.pump(const Duration(milliseconds: 33));
    await tester.sendKeyRepeatEvent(key);
  }
  await tester.sendKeyUpEvent(key);
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}

const _right = LogicalKeyboardKey.arrowRight;
const _left = LogicalKeyboardKey.arrowLeft;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(PlayerScreenHarness.installChannelMocks);
  tearDown(PlayerScreenHarness.uninstallChannelMocks);
  tearDownAll(report.write);

  testWidgets('M26.1 M26.3 every repeat adds a step', (tester) async {
    final player = await _open(tester);
    await _hold(tester, _right, 8);
    expect(player.seeks, [for (var i = 1; i <= 8; i++) _start + _step * i]);
    report.pass('M26.1');

    await _hold(tester, _left, 8);
    expect(player.seeks.last, _start);
    report.pass('M26.3');
    await _close(tester);
  });

  testWidgets('M26.2 M26.5 a late report does not take steps back', (
    tester,
  ) async {
    final player = await _open(tester);
    await _hold(
      tester,
      _right,
      8,
      // The engine is three seeks behind.
      between: (i) async {
        if (i > 3) await _at(tester, player, _start + _step * (i - 3));
      },
    );
    expect(player.seeks.last, _start + _step * 8);
    report.pass('M26.2');

    await _at(tester, player, _start + _step * 8);
    await _at(tester, player, const Duration(seconds: 103));
    await tester.sendKeyEvent(_right);
    expect(player.seeks.last, const Duration(seconds: 108));
    report.pass('M26.5');
    await _close(tester);
  });

  testWidgets('M26.4 a held key stops at both ends', (tester) async {
    final player = await _open(tester);
    await _hold(tester, _left, 20);
    expect(player.seeks.last, Duration.zero);
    await _hold(tester, _right, 60);
    expect(player.seeks.last, _length);
    report.pass('M26.4');
    await _close(tester);
  });

  testWidgets('M26.6 another file or a click starts afresh', (tester) async {
    final player = await _open(tester);
    await _hold(tester, _right, 4);
    final bar = tester.getRect(find.byType(SeekSliderWithHover));
    await tester.tapAt(bar.center);
    await tester.pump(const Duration(milliseconds: 10));
    final clicked = player.seeks.last;
    expect((clicked - _length ~/ 2).abs(), lessThan(_step));
    await tester.sendKeyEvent(_right);
    expect(player.seeks.last, clicked + _step);

    await _hold(tester, _right, 4);
    await tester.tap(find.byTooltip('Next Track (Shift+N)'));
    await tester.pump(const Duration(milliseconds: 400));
    player.emitDuration(_length);
    await _at(tester, player, const Duration(seconds: 2));
    await tester.sendKeyEvent(_right);
    expect(player.seeks.last, const Duration(seconds: 7));
    report.pass('M26.6');
    await _close(tester);
  });

  testWidgets('M26.7 a seek that never arrives is forgotten', (tester) async {
    final player = await _open(tester);
    await _hold(tester, _right, 4);
    sleep(const Duration(milliseconds: 1100));
    await _at(tester, player, _start + const Duration(seconds: 1));
    await tester.sendKeyEvent(_right);
    expect(player.seeks.last, const Duration(seconds: 66));
    report.pass('M26.7');
    await _close(tester);
  });
}
