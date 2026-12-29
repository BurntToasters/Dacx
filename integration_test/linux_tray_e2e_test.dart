import 'dart:io';
import 'dart:isolate';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:window_manager/window_manager.dart';

import 'package:dacx/services/tray_service.dart';

import '../test/support/audit13_report.dart';
import '../test/support/fake_tray_watcher.dart';

/// Real window and tray plugin on Linux. Needs a session bus without a tray:
///
///   dbus-run-session -- xvfb-run -a \
///     fvm flutter test integration_test/linux_tray_e2e_test.dart -d linux
///
/// Failure modes: `test/e2e/audit13_linux_tray.failures.md`.
final report = Audit13Report(
  'linux-tray-window',
  expectedIds: const ['M30.1', 'M30.5'],
);

/// Runs on its own: the tray plugin blocks this isolate while it registers.
Future<void> _runWatcher(SendPort ready) async {
  final client = DBusClient.session();
  await client.registerObject(FakeTrayWatcher(hostRegistered: true));
  await client.requestName(FakeTrayWatcher.name);
  ready.send(null);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(report.write);

  testWidgets('closing to the tray hides the window only if there is a tray', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await windowManager.ensureInitialized();
      await windowManager.show();
      final tray = TrayService(onQuit: () async {});
      addTearDown(tray.dispose);
      await tray.init();
      expect(tray.isInitialized, isTrue);

      expect(await tray.hideToTray(), isFalse);
      expect(await windowManager.isVisible(), isTrue);
      report.pass('M30.1');

      final ready = ReceivePort();
      final watcher = await Isolate.spawn(_runWatcher, ready.sendPort);
      addTearDown(() => watcher.kill(priority: Isolate.immediate));
      await ready.first;
      expect(await tray.hideToTray(), isTrue);
      expect(await windowManager.isVisible(), isFalse);
      await tray.showWindow();
      expect(await windowManager.isVisible(), isTrue);
      report.pass('M30.5');
    });
  }, skip: !Platform.isLinux);
}
