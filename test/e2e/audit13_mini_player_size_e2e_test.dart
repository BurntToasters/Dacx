import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/models/playable_source.dart';
import 'package:dacx/services/headless_player_service.dart';

import '../support/audit13_report.dart';
import '../support/player_screen_harness.dart';

final report = Audit13Report(
  'mini-player-size',
  expectedIds: [for (var i = 1; i <= 4; i++) 'M18.$i'],
);

const _normal = Rect.fromLTWH(200, 100, 1200, 800);
const _screen = Rect.fromLTWH(0, 0, 1920, 1040);
const _seek = Key('mini-player-seek');

/// A window that keeps a normal size below its maximized one. Like on Windows,
/// it is still maximized for a moment after `unmaximize` returns.
class _Window {
  _Window({required this.maximized});

  Rect normal = _normal;
  bool maximized;
  int _queriesUntilNormal = 0;

  Rect get bounds => maximized ? _screen : normal;

  void restoreNow() => maximized = false;

  Future<Object?> handle(MethodCall call) async {
    switch (call.method) {
      case 'isMaximized':
        if (_queriesUntilNormal > 0 && --_queriesUntilNormal == 0) {
          maximized = false;
        }
        return maximized;
      case 'maximize':
        maximized = true;
      case 'unmaximize':
        _queriesUntilNormal = 3;
      case 'isFullScreen':
      case 'isMinimized':
        return false;
      case 'getBounds':
        return {
          'x': bounds.left,
          'y': bounds.top,
          'width': bounds.width,
          'height': bounds.height,
        };
      case 'setBounds':
        final args = call.arguments as Map<Object?, Object?>;
        double read(String key, double old) =>
            (args[key] as num?)?.toDouble() ?? old;
        normal = Rect.fromLTWH(
          read('x', normal.left),
          read('y', normal.top),
          read('width', normal.width),
          read('height', normal.height),
        );
        // Setting a size makes a maximized window a normal one.
        maximized = false;
        _queriesUntilNormal = 0;
      case 'getTitleBarHeight':
        return 0;
    }
    return null;
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 24; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _toggleMini(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await _settle(tester);
}

Future<_Window> _visitMiniPlayer(
  WidgetTester tester, {
  required bool maximized,
}) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices();
  final window = _Window(maximized: maximized);
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    PlayerScreenHarness.windowManagerChannel,
    window.handle,
  );
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: services.debugLog,
      updates: services.updates,
      playerService: HeadlessPlayerService(),
      initialLoadedSource: PlayableSource.file('/audit/film.mkv'),
    ),
  );
  await _settle(tester);
  await _toggleMini(tester);
  expect(find.byKey(_seek), findsOneWidget);
  expect(window.maximized, isFalse);
  expect(window.bounds.width, lessThan(600));
  await _toggleMini(tester);
  expect(find.byKey(_seek), findsNothing);
  return window;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(PlayerScreenHarness.installChannelMocks);
  tearDown(PlayerScreenHarness.uninstallChannelMocks);
  tearDownAll(report.write);

  testWidgets('M18.1 M18.2 M18.4 a maximized window keeps its normal size', (
    tester,
  ) async {
    final window = await _visitMiniPlayer(tester, maximized: true);
    expect(window.maximized, isTrue);
    report.pass('M18.2');
    window.restoreNow();
    expect(window.bounds.size, isNot(_screen.size));
    report.pass('M18.4');
    expect(window.bounds, _normal);
    report.pass('M18.1');
    await tester.pumpWidget(const SizedBox());
    await _settle(tester);
  });

  testWidgets('M18.3 a normal window gets its size and place back', (
    tester,
  ) async {
    final window = await _visitMiniPlayer(tester, maximized: false);
    expect(window.maximized, isFalse);
    expect(window.bounds, _normal);
    report.pass('M18.3');
    await tester.pumpWidget(const SizedBox());
    await _settle(tester);
  });
}
