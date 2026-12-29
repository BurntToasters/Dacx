import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;

import 'package:dacx/l10n/app_localizations_en.dart';
import 'package:dacx/services/self_update/windows_update_lease.dart';
import 'package:dacx/services/self_update_service.dart';
import 'package:dacx/services/headless_player_service.dart';

import '../support/audit13_report.dart';
import '../support/player_screen_harness.dart';

/// Failure modes: `audit13_update_leftovers.failures.md`.
final report = Audit13Report(
  'update-leftovers',
  expectedIds: const [
    'M22.1',
    'M22.2',
    'M22.3',
    'M22.4',
    'M22.5',
    'M22.6',
    'M22.7',
    'M22.8',
  ],
);

const _msi = 'Dacx-Windows-x64.msi';
const _helper = 'dacx-update-helper.exe';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(report.write);

  late Directory root;
  late Directory updates;
  setUp(() {
    root = Directory.systemTemp.createTempSync('dacx-leftovers-');
    updates = Directory(p.join(root.path, 'updates'));
    SelfUpdateService.updateCacheDirOverride = updates;
  });
  tearDown(() {
    SelfUpdateService.updateCacheDirOverride = null;
    root.deleteSync(recursive: true);
  });

  /// The files of one update after the handoff to the helper.
  Directory attempt(String name, String? marker) {
    final dir = Directory(p.join(updates.path, 'attempt-$name'))
      ..createSync(recursive: true);
    File(p.join(dir.path, _msi)).writeAsBytesSync(List.filled(4096, 7));
    File(p.join(dir.path, _helper)).writeAsBytesSync(const [1, 2]);
    if (marker != null) {
      File(p.join(dir.path, SelfUpdateService.windowsUpdateHandoffMarkerName))
          .writeAsStringSync(marker);
    }
    return dir;
  }

  String marker(Object? version) =>
      jsonEncode({'target_version': version, 'started_at_ms': 1});
  final now = DateTime.now().millisecondsSinceEpoch;

  testWidgets('M22.1 M22.8 the start after an update cleans up', (
    tester,
  ) async {
    PackageInfo.setMockInitialValues(
      appName: 'Dacx',
      packageName: 'run.rosie.dacx',
      version: '1.1.1',
      buildNumber: '1',
      buildSignature: '',
    );
    PlayerScreenHarness.installChannelMocks();
    addTearDown(PlayerScreenHarness.uninstallChannelMocks);
    const openFiles = EventChannel('run.rosie.dacx/open_file/events');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockStreamHandler(
      openFiles,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    addTearDown(() => messenger.setMockStreamHandler(openFiles, null));
    final done = attempt('$now-done', marker('1.1.1'));
    File(p.join(updates.path, 'update_pending.json')).writeAsStringSync(
      jsonEncode({
        'target_version': '1.1.1',
        'started_at_ms': now,
        'channel': 'stable',
      }),
    );
    final services = await PlayerScreenHarness.createServices();
    addTearDown(services.settings.dispose);
    final player = HeadlessPlayerService();
    addTearDown(player.dispose);
    PlayerScreenHarness.configureDesktopViewport(tester);
    await tester.pumpWidget(
      PlayerScreenHarness.wrap(
        settings: services.settings,
        debugLog: services.debugLog,
        updates: services.updates,
        playerService: player,
      ),
    );
    final message = find.text(
      AppLocalizationsEn().snackUpdatedToVersion('1.1.1'),
    );
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 25));
      if (!done.existsSync() && message.evaluate().isNotEmpty) break;
    }
    expect(message, findsOneWidget);
    report.pass('M22.8');
    expect(done.existsSync(), isFalse);
    report.pass('M22.1');
    // The cleanup lets go of the update folder, so an update can start.
    WindowsUpdateLease? lease;
    for (var i = 0; i < 40 && lease == null; i++) {
      await tester.pump(const Duration(milliseconds: 25));
      lease = await tester.runAsync<WindowsUpdateLease?>(() async {
        await Future<void>.delayed(const Duration(milliseconds: 25));
        return WindowsUpdateLease.tryAcquire(directory: updates);
      });
    }
    expect(lease, isNotNull);
    await tester.runAsync(lease!.release);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 11));
  });

  Future<void> start(String version) =>
      SelfUpdateService().removeInstalledUpdates(version);

  test('M22.2 M22.3 M22.4 only finished updates are removed', () async {
    final gone = [
      attempt('1700000000000-a', marker('1.1.0')),
      attempt('$now-b', marker('1.1.1-beta.2')),
      attempt('$now-c', marker('1.1.1')),
    ];
    final kept = {
      'M22.3': [
        attempt('1700000000000-d', marker('1.1.2-beta.1')),
        attempt('$now-e', marker('1.2.0')),
        attempt('$now-f', null),
      ],
      'M22.4': [
        attempt('$now-g', ''),
        attempt('$now-h', '{"target_version":'),
        attempt('$now-i', '[]'),
        attempt('$now-j', marker(null)),
        attempt('$now-k', marker('latest')),
      ],
    };
    final all = [...gone, ...kept.values.expand((dirs) => dirs)];
    for (final version in ['', 'unknown', '0.0.0']) {
      await start(version);
      for (final dir in all) {
        expect(File(p.join(dir.path, _msi)).existsSync(), isTrue);
      }
    }
    await start('1.1.1');
    for (final dir in gone) {
      expect(dir.existsSync(), isFalse, reason: dir.path);
    }
    report.pass('M22.2');
    kept.forEach((id, dirs) {
      for (final dir in dirs) {
        expect(File(p.join(dir.path, _msi)).existsSync(), isTrue);
      }
      report.pass(id);
    });
  });

  test('M22.5 nothing is removed while another Dacx updates', () async {
    final done = attempt('$now-a', marker('1.1.0'));
    final lease = await WindowsUpdateLease.tryAcquire(directory: updates);
    await start('1.1.1');
    expect(File(p.join(done.path, _msi)).existsSync(), isTrue);
    await lease!.release();
    await start('1.1.1');
    expect(done.existsSync(), isFalse);
    report.pass('M22.5');
  });

  test('M22.6 a helper that still runs delays only itself', () async {
    final done = attempt('$now-a', marker('1.1.0'));
    final helper = p.join(done.path, _helper);
    // Windows refuses to delete an open file. Elsewhere, a folder without
    // write permission stands in for it.
    final Future<void> Function() finish;
    if (Platform.isWindows) {
      final open = File(helper).openSync();
      finish = open.close;
    } else {
      File(helper).deleteSync();
      Directory(helper).createSync();
      File(p.join(helper, 'x')).writeAsStringSync('x');
      Process.runSync('chmod', ['555', helper]);
      finish = () => Process.run('chmod', ['755', helper]);
    }
    addTearDown(() async => done.existsSync() ? await finish() : null);
    await start('1.1.1');
    expect(File(p.join(done.path, _msi)).existsSync(), isFalse);
    expect(
      FileSystemEntity.typeSync(helper),
      isNot(FileSystemEntityType.notFound),
    );
    await finish();
    await start('1.1.1');
    expect(done.existsSync(), isFalse);
    report.pass('M22.6');
  });

  test('M22.7 a start without leftovers touches nothing', () async {
    await start('1.1.1');
    expect(updates.existsSync(), isFalse);
    updates.createSync();
    File(p.join(updates.path, 'helper.log')).writeAsStringSync('log');
    await start('1.1.1');
    expect(updates.listSync().map((e) => p.basename(e.path)), ['helper.log']);
    final lease = await WindowsUpdateLease.tryAcquire(directory: updates);
    expect(lease, isNotNull);
    await lease!.release();
    report.pass('M22.7');
  });
}
