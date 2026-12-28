import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/screens/settings_screen.dart';
import 'package:dacx/services/debug_log_service.dart';
import 'package:dacx/services/error_log_store.dart';
import 'package:dacx/services/instance_mode_service.dart';
import 'package:dacx/services/player_shortcuts_service.dart';
import 'package:dacx/services/settings_service.dart';
import 'package:dacx/services/update_service.dart';
import 'package:dacx/services/windows_shell_service.dart';
import 'package:dacx/theme/window_visuals.dart';
import 'package:dacx/widgets/settings_row.dart';

import '../support/audit12_report.dart';

const _wideWidth = 1600.0;
const _narrowWidth = 480.0;
const _maxRowWidth = 760.0;

Future<({SettingsService settings, DebugLogService debugLog})> _services({
  bool errorsEnabled = true,
  ErrorLogStore? store,
}) async {
  SharedPreferences.setMockInitialValues({'debug_mode_enabled': true});
  final prefs = await SharedPreferences.getInstance();
  final settings = SettingsService(prefs);
  final debugLog = DebugLogService(
    isEnabled: () => errorsEnabled,
    errorStore: store,
  );
  return (settings: settings, debugLog: debugLog);
}

ThemeData _theme() {
  final scheme = ColorScheme.fromSeed(seedColor: Colors.teal);
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    extensions: [
      WindowVisuals.fromScheme(scheme, blurEnabled: false, blurStrength: 0),
    ],
  );
}

Widget _app(SettingsService s, DebugLogService log) {
  final updates = UpdateService(debugLog: log, debugSource: 'settings_test');
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    theme: _theme(),
    home: SettingsScreen(settings: s, debugLog: log, updateService: updates),
  );
}

Future<void> _pumpAt(
  WidgetTester tester,
  Size size,
  SettingsService s,
  DebugLogService log,
) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(_app(s, log));
  await tester.pumpAndSettle();
}

Finder _rowOf(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(SettingsRow));

/// Scrolls the outer settings list; the accent swatches scroll sideways too.
Future<void> _scrollTo(WidgetTester tester, String title) async {
  await tester.scrollUntilVisible(
    find.text(title),
    300,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
}

Future<void> _tapInRow(WidgetTester tester, String title, String label) async {
  await _scrollTo(tester, title);
  await tester.tap(
    find.descendant(of: _rowOf(title), matching: find.text(label)),
  );
  await tester.pumpAndSettle();
}

Future<void> _resetAllFromMenu(WidgetTester tester) async {
  await _scrollTo(tester, 'Reset to defaults');
  await tester.tap(find.text('Reset to defaults'));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(FilledButton, 'Reset'));
  await tester.pumpAndSettle();
}

RenderBox _rowBox(WidgetTester tester, String title) =>
    tester.renderObject<RenderBox>(_rowOf(title));

double _centreX(RenderBox box) =>
    box.localToGlobal(box.size.center(Offset.zero)).dx;

/// Records every jump list write made through the settings screen hook.
List<List<String>> _captureJumpList() {
  final calls = <List<String>>[];
  final original = SettingsScreen.jumpListWriter;
  SettingsScreen.jumpListWriter = (paths) async => calls.add(paths);
  addTearDown(() => SettingsScreen.jumpListWriter = original);
  return calls;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final report = Audit12Report(
    'settings-screen',
    expectedIds: ['M12.1', 'M12.2', 'M12.3', 'M12.4'],
  );
  tearDownAll(report.write);

  group('M12.1 settings width', () {
    testWidgets('rows are at most 760 wide and centred on a wide window', (
      tester,
    ) async {
      final svc = await _services();
      await _pumpAt(
        tester,
        const Size(_wideWidth, 1000),
        svc.settings,
        svc.debugLog,
      );

      await _scrollTo(tester, 'Update channel');
      final row = _rowBox(tester, 'Update channel');
      expect(row.size.width, closeTo(_maxRowWidth, 0.5));
      expect(_centreX(row), closeTo(_wideWidth / 2, 0.5));
      // The scroll view keeps the full window width so its scrollbar stays at the edge.
      expect(
        tester.getSize(find.byType(ListView).first).width,
        closeTo(_wideWidth, 0.5),
      );
      report.pass('M12.1');
    });

    testWidgets('at 480 px rows keep full width and stack the control', (
      tester,
    ) async {
      final svc = await _services();
      await _pumpAt(
        tester,
        const Size(_narrowWidth, 1000),
        svc.settings,
        svc.debugLog,
      );

      await _scrollTo(tester, 'Update channel');
      final row = _rowBox(tester, 'Update channel');
      expect(row.size.width, closeTo(_narrowWidth, 0.5));
      expect(_centreX(row), closeTo(_narrowWidth / 2, 0.5));
      final control = find.descendant(
        of: _rowOf('Update channel'),
        matching: find.byWidgetPredicate((w) => w is SegmentedButton),
      );
      expect(
        tester.getTopLeft(control).dy,
        greaterThan(tester.getBottomLeft(find.text('Update channel')).dy),
      );
      report.pass('M12.1');
    });
  });

  group('M12.2 Windows jump list', () {
    test('updateJumpList with no paths sends nothing off Windows', () async {
      const channel = MethodChannel(
        InstanceModeService.windowMethodChannelName,
      );
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return true;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      await WindowsShellService.updateJumpList(const []);

      if (Platform.isWindows) {
        expect(calls.single.method, WindowsShellService.updateJumpListMethod);
        expect(calls.single.arguments, isEmpty);
      } else {
        expect(calls, isEmpty);
      }
      report.pass('M12.2');
    });

    testWidgets('Clear recent files asks for an empty jump list', (
      tester,
    ) async {
      final calls = _captureJumpList();
      final svc = await _services();
      svc.settings.addRecentFile('/m/a.mp3');
      await _pumpAt(tester, const Size(800, 600), svc.settings, svc.debugLog);

      await _tapInRow(tester, 'Recent files', 'Clear');

      expect(calls, hasLength(1));
      expect(calls.single, isEmpty);
      expect(svc.settings.recentFiles, isEmpty);
      report.pass('M12.2');
    });

    testWidgets('Reset all asks for an empty jump list', (tester) async {
      final calls = _captureJumpList();
      final svc = await _services();
      svc.settings.addRecentFile('/m/a.mp3');
      await _pumpAt(tester, const Size(800, 600), svc.settings, svc.debugLog);

      await _resetAllFromMenu(tester);

      expect(calls, hasLength(1));
      expect(calls.single, isEmpty);
      report.pass('M12.2');
    });
  });

  group('M12.3 stored errors', () {
    late Directory tmp;
    late String logPath;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('audit12_settings_');
      logPath = '${tmp.path}${Platform.pathSeparator}${ErrorLogStore.fileName}';
      File(logPath).writeAsStringSync('2026-01-01 boom\n');
    });

    tearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    testWidgets('Clear recent files deletes errors.log and keeps entries', (
      tester,
    ) async {
      _captureJumpList();
      final svc = await _services(store: ErrorLogStore(logPath));
      svc.settings.addRecentFile('/m/a.mp3');
      svc.debugLog.log(category: DebugLogCategory.ui, event: 'tap_1');
      final before = svc.debugLog.entryCount;
      await _pumpAt(tester, const Size(800, 600), svc.settings, svc.debugLog);

      await _tapInRow(tester, 'Recent files', 'Clear');

      expect(File(logPath).existsSync(), isFalse);
      expect(svc.debugLog.entryCount, greaterThanOrEqualTo(before));
      report.pass('M12.3');
    });

    testWidgets('Reset all deletes errors.log', (tester) async {
      _captureJumpList();
      final svc = await _services(store: ErrorLogStore(logPath));
      await _pumpAt(tester, const Size(800, 600), svc.settings, svc.debugLog);

      await _resetAllFromMenu(tester);

      expect(File(logPath).existsSync(), isFalse);
      report.pass('M12.3');
    });
  });

  group('M12.4 General rows and subtitles', () {
    testWidgets('General rows follow the new order', (tester) async {
      final svc = await _services();
      await _pumpAt(tester, const Size(900, 3000), svc.settings, svc.debugLog);

      const titles = [
        'Check for updates on launch',
        'Update channel',
        'Check for updates',
        'Recent files',
        'Keyboard shortcuts',
      ];
      final tops = [for (final t in titles) tester.getTopLeft(find.text(t)).dy];
      for (var i = 1; i < tops.length; i++) {
        expect(tops[i], greaterThan(tops[i - 1]), reason: titles[i]);
      }
      report.pass('M12.4');
    });

    testWidgets(
      'Keyboard shortcuts and multiple-window subtitles use the shortcut',
      (tester) async {
        final svc = await _services();
        await _pumpAt(
          tester,
          const Size(900, 3000),
          svc.settings,
          svc.debugLog,
        );
        final l10n = AppLocalizations.of(
          tester.element(find.byType(SettingsScreen)),
        );

        expect(
          find.text(l10n.settingsKeyboardShortcutsSubtitle),
          findsOneWidget,
        );
        expect(find.text(l10n.keybindsTip), findsNothing);

        final hint = PlayerShortcutsService.displayHint(
          svc.settings,
          PlayerShortcutAction.newWindow,
        );
        expect(hint, isNotNull);
        expect(
          find.text(
            l10n.settingsAllowMultipleWindowsSubtitleWithShortcut(hint!),
          ),
          findsOneWidget,
        );
        report.pass('M12.4');
      },
    );

    testWidgets('unbound New window subtitle names no shortcut', (
      tester,
    ) async {
      final svc = await _services();
      svc.settings.keybinds = {
        ...svc.settings.keybinds,
        PlayerShortcutAction.newWindow.name: <String>[],
      };
      await _pumpAt(tester, const Size(900, 3000), svc.settings, svc.debugLog);
      final l10n = AppLocalizations.of(
        tester.element(find.byType(SettingsScreen)),
      );
      expect(
        PlayerShortcutsService.displayHint(
          svc.settings,
          PlayerShortcutAction.newWindow,
        ),
        isNull,
      );
      final texts = tester
          .widgetList<Text>(
            find.descendant(
              of: find.byType(SettingsScreen),
              matching: find.byType(Text),
            ),
          )
          .map((t) => t.data ?? '');
      expect(texts, everyElement(isNot(contains('Ctrl/Cmd'))));
      expect(
        find.text(l10n.settingsAllowMultipleWindowsSubtitleNoShortcut),
        findsOneWidget,
      );
      report.pass('M12.4');
    });

    testWidgets('licence page shows the shared legalese', (tester) async {
      final svc = await _services();
      await _pumpAt(tester, const Size(900, 3000), svc.settings, svc.debugLog);
      final l10n = AppLocalizations.of(
        tester.element(find.byType(SettingsScreen)),
      );

      await _scrollTo(tester, l10n.settingsOpenSourceLicenses);
      await tester.tap(find.text(l10n.settingsOpenSourceLicenses));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text(l10n.aboutLegalese), findsOneWidget);
      report.pass('M12.4');
    });
  });
}
