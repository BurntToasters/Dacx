import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/services/settings_service.dart';

import '../support/audit13_report.dart';
import '../support/player_screen_harness.dart';

/// Failure modes: `audit13_open_recent.failures.md`.
final report = Audit13Report(
  'open-recent',
  expectedIds: Platform.isMacOS
      ? const ['M35.1', 'M35.2', 'M35.3']
      : const ['M35.4'],
);

const _opened = '/audit/just-opened.mp3';

final _recentPings = <MethodCall>[];

void _installRecentChannel() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(PlayerScreenHarness.windowMethodsChannel, (
        call,
      ) async {
        if (call.method == 'recentFilesChanged') {
          _recentPings.add(call);
        }
        PlayerScreenHarness.windowMethodsCalls.add(call);
        return true;
      });
}

Future<SettingsService> _pumpPlayer(WidgetTester tester) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices();
  addTearDown(services.settings.dispose);
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: services.debugLog,
      updates: services.updates,
    ),
  );
  await tester.pump();
  await tester.pump();
  _recentPings.clear();
  return services.settings;
}

Future<void> _untilRecents(
  WidgetTester tester,
  SettingsService settings,
) async {
  for (var i = 0; i < 40; i++) {
    if (settings.recentFiles.contains(_opened)) return;
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    PlayerScreenHarness.installChannelMocks();
    _recentPings.clear();
    _installRecentChannel();
  });
  tearDown(() {
    PlayerScreenHarness.uninstallChannelMocks();
    _recentPings.clear();
  });
  tearDownAll(report.write);

  testWidgets('M35.1 M35.2 M35.3 Open Recent follows the list', (tester) async {
    final settings = await _pumpPlayer(tester);

    settings.addRecentFile(_opened);
    await _untilRecents(tester, settings);
    await tester.pump();
    expect(settings.recentFiles, contains(_opened));
    expect(_recentPings, isNotEmpty);
    report.pass('M35.1');

    final afterOpen = _recentPings.length;
    settings.alwaysOnTop = !settings.alwaysOnTop;
    await tester.pump();
    expect(_recentPings.length, afterOpen);
    report.pass('M35.2');

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    final afterDispose = _recentPings.length;
    settings.addRecentFile('/audit/after-dispose.mp3');
    await tester.pump();
    expect(_recentPings.length, afterDispose);
    report.pass('M35.3');
  }, skip: !Platform.isMacOS);

  testWidgets('M35.4 other platforms stay silent', (tester) async {
    final settings = await _pumpPlayer(tester);
    settings.addRecentFile(_opened);
    await _untilRecents(tester, settings);
    await tester.pump();
    expect(_recentPings, isEmpty);
    report.pass('M35.4');
  }, skip: Platform.isMacOS);
}
