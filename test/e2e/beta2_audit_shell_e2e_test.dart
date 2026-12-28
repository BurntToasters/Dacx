import 'dart:async';

import 'package:dacx/app/window_startup.dart';
import 'package:dacx/main.dart';
import 'package:dacx/services/app_exit_hooks.dart';
import 'package:dacx/services/debug_log_service.dart';
import 'package:dacx/services/settings_service.dart';
import 'package:dacx/services/update_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/audit9_report.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final report = Audit9Report(
    'beta2-audit-shell',
    expectedIds: [for (var i = 1; i <= 7; i++) 'SH.$i'],
  );
  tearDownAll(report.write);
  const primary = Rect.fromLTWH(0, 0, 1920, 1040);
  const secondary = Rect.fromLTWH(-1920, 0, 1920, 1080);
  const size = Size(960, 600);

  test('SH.1 disconnected left display is not restored', () async {
    expect(
      await visibleWindowPosition(
        const Offset(-1600, 100),
        size,
        readWorkAreas: () async => [primary],
      ),
      isNull,
    );
    report.pass('SH.1');
  });

  test('SH.2 connected negative-origin display is retained', () async {
    expect(
      await visibleWindowPosition(
        const Offset(-1600, 100),
        size,
        readWorkAreas: () async => [primary, secondary],
      ),
      const Offset(-1600, 100),
    );
    report.pass('SH.2');
  });

  test('SH.3 inaccessible title bar is recentered', () async {
    for (final position in [
      const Offset(100, -100),
      const Offset(100, 1200),
      const Offset(1910, 100),
    ]) {
      expect(
        await visibleWindowPosition(
          position,
          size,
          readWorkAreas: () async => [primary],
        ),
        isNull,
      );
    }
    report.pass('SH.3');
  });

  test('SH.4 missing or failed screen data preserves valid position', () async {
    const position = Offset(100, 100);
    expect(
      await visibleWindowPosition(
        position,
        size,
        readWorkAreas: () async => [],
      ),
      position,
    );
    expect(
      await visibleWindowPosition(
        position,
        size,
        readWorkAreas: () async => throw StateError('screen unavailable'),
      ),
      position,
    );
    expect(
      await visibleWindowPosition(
        const Offset(double.nan, 100),
        size,
        readWorkAreas: () async => [primary],
      ),
      isNull,
    );
    report.pass('SH.4');
  });

  testWidgets('SH.5 slow display enumeration does not block startup', (
    tester,
  ) async {
    final pending = Completer<List<Rect>>();
    Offset? result;
    var complete = false;
    unawaited(
      visibleWindowPosition(
        const Offset(100, 100),
        size,
        readWorkAreas: () => pending.future,
      ).then((value) {
        result = value;
        complete = true;
      }),
    );
    await tester.pump(const Duration(seconds: 2));
    expect(complete, isTrue);
    expect(result, const Offset(100, 100));
    pending.complete([primary]);
    report.pass('SH.5');
  });

  testWidgets('SH.6 close waits for hooks and ignores duplicate close', (
    tester,
  ) async {
    const channel = MethodChannel('window_manager');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'isVisible') return true;
      return null;
    });
    for (final name in [
      'com.alexmercerind/flutter_acrylic',
      'macos_window_utils/window_manipulator',
      'run.rosie.dacx/window/methods',
    ]) {
      messenger.setMockMethodCallHandler(
        MethodChannel(name),
        (_) async => null,
      );
    }
    SharedPreferences.setMockInitialValues({
      'settings_schema_version': SettingsService.currentSchemaVersion,
    });
    final settings = SettingsService(await SharedPreferences.getInstance());
    final debugLog = DebugLogService(isEnabled: () => false);
    await tester.pumpWidget(
      DacxApp(
        settings: settings,
        debugLog: debugLog,
        updateService: UpdateService(debugLog: debugLog),
        shouldWarnForInstallLocation: () => false,
        homeBuilder: (_, _) => const SizedBox.expand(),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(
      calls.where((call) => call.method == 'setPreventClose').last.arguments,
      {'isPreventClose': true},
    );
    final release = Completer<void>();
    var hookCalls = 0;
    Future<void> delayedHook() {
      hookCalls++;
      return release.future;
    }

    AppExitHooks.add(delayedHook);
    addTearDown(() => AppExitHooks.remove(delayedHook));
    Future<void> close() async {
      await messenger.handlePlatformMessage(
        'window_manager',
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('onEvent', {'eventName': 'close'}),
        ),
        (_) {},
      );
    }

    await close();
    await close();
    await tester.pump();
    expect(hookCalls, 1);
    expect(calls.where((call) => call.method == 'destroy'), isEmpty);
    release.complete();
    await tester.pump();
    await tester.pump();
    expect(calls.where((call) => call.method == 'destroy'), hasLength(1));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
    messenger.setMockMethodCallHandler(channel, null);
    report.pass('SH.6');
  });

  test('SH.7 failing exit hook does not suppress later work', () async {
    var completed = false;
    Future<void> failed() async => throw StateError('injected');
    Future<void> later() async => completed = true;
    AppExitHooks.add(failed);
    AppExitHooks.add(later);
    try {
      await AppExitHooks.runAll();
      expect(completed, isTrue);
    } finally {
      AppExitHooks.remove(failed);
      AppExitHooks.remove(later);
    }
    report.pass('SH.7');
  });
}
