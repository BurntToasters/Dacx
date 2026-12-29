import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/update_service.dart';

import '../support/audit13_report.dart';
import '../support/player_screen_harness.dart';

/// Failure modes: `audit13_update_check_start.failures.md`.
final report = Audit13Report(
  'update-check-start',
  expectedIds: [for (var i = 1; i <= 5; i++) 'M33.$i'],
);

/// An update service that records what it does, in order.
class _Rig {
  _Rig({this.prepareTime = Duration.zero, this.serverAnswers = true}) {
    updates = UpdateService(
      packageInfoLoader: () async => PackageInfo(
        appName: 'Dacx',
        packageName: 'run.rosie.dacx',
        version: '1.0.0',
        buildNumber: '1',
      ),
      currentVersionLoader: (_) async => '1.0.0',
      prepareHttp: () async {
        steps.add('certificates');
        await Future<void>.delayed(prepareTime);
        steps.add('ready');
      },
      httpGet: (uri, {headers}) {
        steps.add('request');
        if (!serverAnswers) return Completer<http.Response>().future;
        return Future.value(
          http.Response(
            '{"tag_name":"v1.0.0","html_url":'
            '"https://github.com/BurntToasters/Dacx/releases/tag/v1.0.0"}',
            200,
          ),
        );
      },
    );
  }

  final Duration prepareTime;
  final bool serverAnswers;
  final List<String> steps = [];
  late final UpdateService updates;
}

/// Starts the player screen and returns the steps of its update check.
Future<List<String>> _start(
  WidgetTester tester,
  Map<String, Object> prefs,
) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices(prefs: prefs);
  final rig = _Rig();
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: services.debugLog,
      updates: rig.updates,
      playerService: HeadlessPlayerService(),
    ),
  );
  await tester.pump(const Duration(seconds: 1));
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 5));
  return rig.steps;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(PlayerScreenHarness.installChannelMocks);
  tearDown(PlayerScreenHarness.uninstallChannelMocks);
  tearDownAll(report.write);

  testWidgets('M33.1 a slow certificate step does not fail the check', (
    tester,
  ) async {
    final rig = _Rig(prepareTime: const Duration(seconds: 11));
    final check = rig.updates.checkForUpdate();
    await tester.pump(const Duration(seconds: 12));
    await check;
    expect(rig.updates.lastCheckSucceeded, isTrue);
    report.pass('M33.1');
  });

  testWidgets('M33.2 M33.3 nothing runs unless a check is due', (tester) async {
    expect(
      await _start(tester, {
        'update_last_check': DateTime.now().millisecondsSinceEpoch - 1000,
      }),
      isEmpty,
    );
    report.pass('M33.2');
    expect(await _start(tester, {'update_check_enabled': false}), isEmpty);
    report.pass('M33.3');
  });

  testWidgets('M33.4 a server that never answers ends the check', (
    tester,
  ) async {
    final rig = _Rig(serverAnswers: false);
    var done = false;
    unawaited(rig.updates.checkForUpdate().then((_) => done = true));
    await tester.pump(const Duration(seconds: 9));
    expect(done, isFalse);
    await tester.pump(const Duration(seconds: 2));
    expect(done, isTrue);
    expect(rig.updates.lastCheckNetworkError, isTrue);
    report.pass('M33.4');
  });

  testWidgets('M33.5 a due check loads the certificates first', (tester) async {
    expect(await _start(tester, const {}), [
      'certificates',
      'ready',
      'request',
    ]);
    report.pass('M33.5');
  });
}
