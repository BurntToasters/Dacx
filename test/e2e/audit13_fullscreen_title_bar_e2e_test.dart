import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/models/playable_source.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/widgets/custom_title_bar.dart';

import '../support/audit13_report.dart';
import '../support/player_screen_harness.dart';

final report = Audit13Report(
  'fullscreen-title-bar',
  expectedIds: [for (var i = 1; i <= 6; i++) 'M19.$i'],
);

const _actions = {
  'minimize',
  'maximize',
  'unmaximize',
  'startDragging',
  'close',
  'setFullScreen',
};

/// Window calls the title bar caused, in order.
List<String> _calls() => [
  for (final call in PlayerScreenHarness.windowManagerCalls)
    if (_actions.contains(call.method)) call.method,
];

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _start(WidgetTester tester, {required bool fullscreen}) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices();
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
  if (fullscreen) {
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await _settle(tester);
    expect(PlayerScreenHarness.fullscreenCalls, isNotEmpty);
  }
  PlayerScreenHarness.windowManagerCalls.clear();
}

Future<void> _press(WidgetTester tester, String label) async {
  await tester.tap(find.bySemanticsLabel('$label window'));
  await _settle(tester);
}

Offset _titleArea(WidgetTester tester) =>
    tester.getTopLeft(find.byType(CustomTitleBar)) + const Offset(300, 16);

Future<void> _doubleClickTitle(WidgetTester tester) async {
  await tester.tapAt(_titleArea(tester));
  await tester.pump(const Duration(milliseconds: 80));
  await tester.tapAt(_titleArea(tester));
  await _settle(tester);
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 5));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    PlayerScreenHarness.installChannelMocks();
    CustomTitleBar.debugWindowControlsOverride = true;
  });
  tearDown(() {
    CustomTitleBar.debugWindowControlsOverride = null;
    PlayerScreenHarness.uninstallChannelMocks();
  });
  tearDownAll(report.write);

  testWidgets('M19.1 minimize leaves fullscreen first', (tester) async {
    await _start(tester, fullscreen: true);
    await _press(tester, 'Minimize');
    expect(_calls(), ['setFullScreen', 'minimize']);
    report.pass('M19.1');
    await _close(tester);
  });

  testWidgets('M19.2 the middle button leaves fullscreen', (tester) async {
    await _start(tester, fullscreen: true);
    await _press(tester, 'Restore');
    expect(_calls(), ['setFullScreen']);
    expect(find.bySemanticsLabel('Maximize window'), findsOneWidget);
    report.pass('M19.2');
    await _close(tester);
  });

  testWidgets('M19.3 a double-click on the title leaves fullscreen', (
    tester,
  ) async {
    await _start(tester, fullscreen: true);
    await _doubleClickTitle(tester);
    expect(_calls(), ['setFullScreen']);
    report.pass('M19.3');
    await _close(tester);
  });

  testWidgets('M19.4 the title does not drag in fullscreen', (tester) async {
    await _start(tester, fullscreen: true);
    await tester.dragFrom(_titleArea(tester), const Offset(80, 60));
    await _settle(tester);
    expect(_calls(), isEmpty);
    report.pass('M19.4');
    await _close(tester);
  });

  testWidgets('M19.5 a normal window behaves as before', (tester) async {
    await _start(tester, fullscreen: false);
    await _press(tester, 'Minimize');
    await _press(tester, 'Maximize');
    await _doubleClickTitle(tester);
    await tester.dragFrom(_titleArea(tester), const Offset(80, 60));
    await _settle(tester);
    expect(_calls(), ['minimize', 'maximize', 'maximize', 'startDragging']);
    report.pass('M19.5');
    await _close(tester);
  });

  testWidgets('M19.6 close still closes in fullscreen', (tester) async {
    await _start(tester, fullscreen: true);
    await _press(tester, 'Close');
    expect(_calls(), ['close']);
    report.pass('M19.6');
    await _close(tester);
  });
}
