import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:dacx/models/playable_source.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/widgets/custom_title_bar.dart';

import '../support/audit10_report.dart';
import '../support/player_screen_harness.dart';

final report = Audit10Report(
  'window-title',
  expectedIds: const ['M9.1', 'M9.2', 'M9.3', 'M9.4', 'M9.5', 'M9.6'],
);

const _appName = 'Dacx';
const _suffix = ' - Dacx';
const _maxTitle = 120;

late Directory _tempDir;

String _touch(String name) {
  final file = File(p.join(_tempDir.path, name));
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(const []);
  return file.path;
}

/// Every title passed to `window_manager.setTitle`, in call order.
List<String> _titles() => [
  for (final call in PlayerScreenHarness.windowManagerCalls)
    if (call.method == 'setTitle')
      (call.arguments as Map<Object?, Object?>)['title']! as String,
];

Future<void> _settle(WidgetTester tester, {int steps = 8}) async {
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<HeadlessPlayerService> _pump(
  WidgetTester tester, {
  PlayableSource? pending,
  List<PlayableSource>? playlist,
}) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices();
  addTearDown(services.settings.dispose);
  final player = HeadlessPlayerService();
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: services.debugLog,
      updates: services.updates,
      playerService: player,
      headlessMediaSurface: true,
      initialPendingLoad: pending,
      initialPlaylistSources: playlist,
    ),
  );
  await _settle(tester, steps: 12);
  return player;
}

Future<void> _openQueueAndPlay(WidgetTester tester, String name) async {
  await tester.tap(find.byTooltip('Play Queue'));
  await tester.pumpAndSettle();
  await tester.tap(
    find.descendant(of: find.byType(Drawer), matching: find.text(name)),
  );
  await _settle(tester);
}

Future<void> _pressShiftS(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await _settle(tester);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    _tempDir = Directory.systemTemp.createTempSync('audit10_window_title_');
    PlayerScreenHarness.installChannelMocks();
  });

  tearDown(() {
    PlayerScreenHarness.uninstallChannelMocks();
    if (_tempDir.existsSync()) _tempDir.deleteSync(recursive: true);
  });

  tearDownAll(report.write);

  testWidgets('M9.1 a load sets the window title to the media name', (
    tester,
  ) async {
    final track = _touch('track.mp3');
    await _pump(tester, pending: PlayableSource.file(track));
    expect(_titles().last, 'track.mp3$_suffix');
    report.pass('M9.1');
  });

  testWidgets('M9.2 stop resets the window title to Dacx', (tester) async {
    final track = _touch('stop_me.mp3');
    await _pump(tester, pending: PlayableSource.file(track));
    expect(_titles().last, 'stop_me.mp3$_suffix');
    await _pressShiftS(tester);
    expect(_titles().last, _appName);
    report.pass('M9.2');
  });

  testWidgets('M9.2 a failed load resets the window title to Dacx', (
    tester,
  ) async {
    final good = _touch('good.mp3');
    final bad = _touch('bad.mp3');
    final player = await _pump(
      tester,
      pending: PlayableSource.file(good),
      playlist: [PlayableSource.file(good), PlayableSource.file(bad)],
    );
    player.failOpenPaths([bad]);
    expect(_titles().last, 'good.mp3$_suffix');
    await _openQueueAndPlay(tester, 'bad.mp3');
    expect(player.openAttemptPaths, contains(bad));
    expect(_titles().last, _appName);
    report.pass('M9.2');
  });

  testWidgets('M9.3 position ticks do not call setTitle again', (tester) async {
    final track = _touch('steady.mp3');
    final player = await _pump(tester, pending: PlayableSource.file(track));
    final before = _titles().length;
    expect(before, greaterThan(0));
    for (var ms = 1000; ms <= 5000; ms += 1000) {
      player.emitPosition(Duration(milliseconds: ms));
      await _settle(tester, steps: 2);
    }
    expect(_titles().length, before);
    report.pass('M9.3');
  });

  testWidgets('M9.4 the title bar shows the media title and never overflows', (
    tester,
  ) async {
    final longName = '${'a' * 200}.mp3';
    await _pump(tester, pending: PlayableSource.file(_touch(longName)));
    final shown = tester.widget<CustomTitleBar>(find.byType(CustomTitleBar));
    final title = shown.title;
    expect(title, isNot(_appName));
    expect(title, endsWith('…$_suffix'));
    expect(title.length, lessThanOrEqualTo(_maxTitle));
    expect(_titles().last, title);
    if (!Platform.isLinux) {
      final text = tester.widget<Text>(find.text(title));
      expect(text.maxLines, 1);
      expect(text.overflow, TextOverflow.ellipsis);
    }
    expect(tester.takeException(), isNull);
    report.pass('M9.4');
  });

  testWidgets('M9.5 a URL with credentials never reaches the title', (
    tester,
  ) async {
    const url = 'https://user:pass@example.com/media/a.mp3?token=secret';
    final player = await _pump(tester, pending: PlayableSource.url(url));
    expect(player.openAttemptPaths, isNot(contains(url)));
    for (final title in _titles()) {
      expect(title, _appName);
    }
    report.pass('M9.5');
  });

  testWidgets('M9.5 a URL with a query string shows only its path name', (
    tester,
  ) async {
    const url = 'https://example.com/media/a.mp3?token=secret';
    await _pump(tester, pending: PlayableSource.url(url));
    final titles = _titles();
    expect(titles, isNotEmpty);
    expect(titles.last, 'a.mp3$_suffix');
    for (final title in titles) {
      expect(title, isNot(contains('token')));
      expect(title, isNot(contains('secret')));
      expect(title, isNot(contains('?')));
    }
    report.pass('M9.5');
  });

  testWidgets('M9.6 a metadata title that arrives later updates the title', (
    tester,
  ) async {
    final track = _touch('late.mp3');
    final player = await _pump(tester, pending: PlayableSource.file(track));
    expect(_titles().last, 'late.mp3$_suffix');
    await player.setProperty('metadata/by-key/title', 'Later Title');
    player.emitDuration(const Duration(minutes: 3));
    await _settle(tester, steps: 12);
    expect(_titles().last, 'Later Title$_suffix');
    report.pass('M9.6');
  });
}
