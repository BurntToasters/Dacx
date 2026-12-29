import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

import 'package:dacx/services/tray_service.dart';

import '../test/support/audit13_report.dart';

/// Real window and menu bar icon on macOS. When macOS quits the app, the run
/// ends without a result and counts as failed.
///
/// Failure modes: `test/e2e/audit13_mac_tray.failures.md`.
final report = Audit13Report(
  'mac-tray',
  expectedIds: const ['M34.1', 'M34.2', 'M34.3', 'M34.4'],
);

Future<bool> _until(
  Future<bool> Function() check, {
  Duration limit = const Duration(seconds: 8),
}) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < limit) {
    if (await check()) return true;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  return check();
}

Future<bool> _visible() => windowManager.isVisible();
Future<bool> _hidden() async => !await windowManager.isVisible();

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(report.write);

  testWidgets('Dacx stays in the menu bar and comes back', (tester) async {
    await tester.runAsync(() async {
      await windowManager.ensureInitialized();
      await windowManager.show();
      expect(await _until(_visible), isTrue);
      final tray = TrayService(onQuit: () async {});
      addTearDown(tray.dispose);
      await tray.init();
      expect(tray.isInitialized, isTrue);

      expect(await tray.hideToTray(), isTrue);
      expect(await _until(_hidden), isTrue);
      // macOS asks about quitting shortly after the last window is gone.
      await Future<void>.delayed(const Duration(seconds: 3));
      expect(await _hidden(), isTrue);
      report.pass('M34.1');

      // Opened the way Finder does it, with this very app.
      final exe = Platform.resolvedExecutable;
      final app = exe.substring(0, exe.indexOf('.app/') + 4);
      final dir = Directory.systemTemp.createTempSync('dacx-mac-tray-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File(p.join(dir.path, 'a.wav'))..writeAsBytesSync([0]);
      final opened = await Process.run('/usr/bin/open', ['-a', app, file.path]);
      expect(opened.exitCode, 0, reason: '${opened.stderr}');
      expect(await _until(_visible), isTrue);
      report.pass('M34.2');

      await windowManager.setFullScreen(true);
      expect(await _until(windowManager.isFullScreen), isTrue);
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(await tray.hideToTray(), isTrue);
      expect(await windowManager.isFullScreen(), isFalse);
      expect(await _until(_hidden), isTrue);
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(await _hidden(), isTrue);
      report.pass('M34.3');

      await tray.showWindow();
      expect(await _until(_visible), isTrue);
      expect(await windowManager.isFullScreen(), isFalse);
      report.pass('M34.4');
    });
  }, skip: !Platform.isMacOS);
}
