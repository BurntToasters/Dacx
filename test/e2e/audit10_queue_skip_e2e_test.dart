import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/models/playable_source.dart';
import 'package:dacx/services/headless_player_service.dart';

import '../support/audit10_report.dart';
import '../support/player_screen_harness.dart';

const _openFailed = 'Could not open file. Try another file.';
const _nextTooltip = 'Next Track (Shift+N)';
const _previousTooltip = 'Previous Track (Shift+P)';
const _loopAllPrefs = {'playback_loop_mode': 'loop'};

PlayableSource _file(String name) => PlayableSource.file('/media/$name.mp3');

Future<void> pumpFor(WidgetTester tester, int ms) async {
  for (var elapsed = 0; elapsed < ms; elapsed += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Pumps for [ms] and returns each distinct snackbar text seen meanwhile.
Future<List<String>> collectTexts(WidgetTester tester, {int ms = 1500}) async {
  final seen = <String>[];
  for (var elapsed = 0; elapsed < ms; elapsed += 50) {
    final texts = find.descendant(
      of: find.byType(SnackBar),
      matching: find.byType(Text),
    );
    for (final element in texts.evaluate()) {
      final data = (element.widget as Text).data;
      if (data != null && !seen.contains(data)) seen.add(data);
    }
    await tester.pump(const Duration(milliseconds: 50));
  }
  return seen;
}

Future<HeadlessPlayerService> pumpQueue(
  WidgetTester tester, {
  required List<PlayableSource> playlist,
  required PlayableSource start,
  required Iterable<String> failing,
  Map<String, Object> prefs = const {},
}) async {
  final player = HeadlessPlayerService()..failOpenPaths(failing);
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices(prefs: prefs);
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: services.debugLog,
      updates: services.updates,
      playerService: player,
      initialPlaylistSources: playlist,
      initialPendingLoad: start,
    ),
  );
  await pumpFor(tester, 400);
  return player;
}

List<String> _attempts(HeadlessPlayerService player, int from) =>
    player.openAttemptPaths.sublist(from);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final report = Audit10Report(
    'queue-skip',
    expectedIds: const ['M2.1', 'M2.2', 'M2.3', 'M2.4', 'M2.5', 'M2.6'],
  );
  tearDownAll(report.write);

  setUp(PlayerScreenHarness.installChannelMocks);
  tearDown(PlayerScreenHarness.uninstallChannelMocks);

  group('Finding 2: queue skip', () {
    testWidgets('M2.1 an unplayable item is skipped to the next playable one', (
      tester,
    ) async {
      final a = _file('a');
      final b = _file('b');
      final c = _file('c');
      final player = await pumpQueue(
        tester,
        playlist: [a, b, c],
        start: a,
        failing: [b.value],
      );

      await tester.tap(find.byTooltip(_nextTooltip));
      final texts = await collectTexts(tester);

      expect(player.openCalls.last.path, c.value);
      expect(texts, [_openFailed]);
      report.pass('M2.1');
    });

    testWidgets('M2.2 several skipped items show one summary', (tester) async {
      final a = _file('a');
      final failing = [for (var i = 1; i <= 4; i++) _file('bad$i')];
      final c = _file('c');
      final player = await pumpQueue(
        tester,
        playlist: [a, ...failing, c],
        start: a,
        failing: failing.map((f) => f.value),
      );

      await tester.tap(find.byTooltip(_nextTooltip));
      final texts = await collectTexts(tester);

      expect(player.openCalls.last.path, c.value);
      expect(texts, ['4 files could not be opened']);
      report.pass('M2.2');
    });

    testWidgets('M2.3 previous keeps moving backwards past unplayable items', (
      tester,
    ) async {
      final a = _file('a');
      final b = _file('b');
      final c = _file('c');
      final player = await pumpQueue(
        tester,
        playlist: [a, b, c],
        start: c,
        failing: [b.value],
      );
      final before = player.openAttemptPaths.length;

      await tester.tap(find.byTooltip(_previousTooltip));
      await collectTexts(tester);

      expect(_attempts(player, before), [b.value, a.value]);
      expect(player.openCalls.last.path, a.value);
      report.pass('M2.3');
    });

    testWidgets('M2.4 without wrap the skip stops at the queue end', (
      tester,
    ) async {
      final a = _file('a');
      final b = _file('b');
      final c = _file('c');
      final player = await pumpQueue(
        tester,
        playlist: [a, b, c],
        start: a,
        failing: [b.value, c.value],
      );
      final before = player.openAttemptPaths.length;

      await tester.tap(find.byTooltip(_nextTooltip));
      final texts = await collectTexts(tester);

      expect(_attempts(player, before), [b.value, c.value]);
      expect(texts, ['2 files could not be opened']);
      report.pass('M2.4');
    });

    testWidgets('M2.4 with wrap and nothing playable tries one lap only', (
      tester,
    ) async {
      final a = _file('a');
      final b = _file('b');
      final c = _file('c');
      final player = await pumpQueue(
        tester,
        playlist: [a, b, c],
        start: a,
        failing: const [],
        prefs: _loopAllPrefs,
      );
      final before = player.openAttemptPaths.length;
      player.failOpenPaths([a.value, b.value, c.value]);

      await tester.tap(find.byTooltip(_nextTooltip));
      final texts = await collectTexts(tester, ms: 2000);

      expect(_attempts(player, before), [b.value, c.value, a.value]);
      expect(texts, ['3 files could not be opened']);
      report.pass('M2.4');
    });

    testWidgets('M2.5 the index follows the item that plays after a skip', (
      tester,
    ) async {
      final a = _file('a');
      final b = _file('b');
      final c = _file('c');
      final d = _file('d');
      final player = await pumpQueue(
        tester,
        playlist: [a, b, c, d],
        start: a,
        failing: [b.value],
      );

      await tester.tap(find.byTooltip(_nextTooltip));
      await collectTexts(tester);
      // The skip snackbar covers the dock until it times out.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(_nextTooltip));
      await collectTexts(tester);

      expect(player.openCalls.map((call) => call.path).toList(), [
        a.value,
        c.value,
        d.value,
      ]);
      report.pass('M2.5');
    });

    testWidgets('M2.6 a playable next item shows no message', (tester) async {
      final a = _file('a');
      final b = _file('b');
      final player = await pumpQueue(
        tester,
        playlist: [a, b],
        start: a,
        failing: const [],
      );

      await tester.tap(find.byTooltip(_nextTooltip));
      final texts = await collectTexts(tester);

      expect(texts, isEmpty);
      expect(player.openCalls.map((call) => call.path).toList(), [
        a.value,
        b.value,
      ]);
      report.pass('M2.6');
    });
  });
}
