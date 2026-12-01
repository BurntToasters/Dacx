import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/services/player_shortcuts_service.dart';
import 'package:dacx/services/settings_service.dart';
import 'package:dacx/widgets/keybinds_dialog.dart';

import '../support/audit10_report.dart';

final _l10n = lookupAppLocalizations(const Locale('en'));

Future<SettingsService> _settingsWith(
  Map<String, List<String>> keybinds,
) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final settings = SettingsService(prefs);
  settings.keybinds = keybinds;
  return settings;
}

Future<void> _openDialog(WidgetTester tester, SettingsService settings) async {
  tester.view.physicalSize = const Size(1200, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () =>
                  showKeybindsDialog(context: context, settings: settings),
              child: const Text('open-keybinds'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open-keybinds'));
  await tester.pumpAndSettle();
}

/// Taps the edit button on [action]'s row, holds [modifiers] while pressing
/// [key], saves the capture, then confirms or cancels the reassignment.
Future<void> _reassign(
  WidgetTester tester, {
  required PlayerShortcutAction action,
  required List<LogicalKeyboardKey> modifiers,
  required LogicalKeyboardKey key,
  required bool confirm,
}) async {
  final row = find.widgetWithText(
    ListTile,
    shortcutActionLabel(action, l10n: _l10n),
  );
  await tester.tap(find.descendant(of: row, matching: find.byIcon(Icons.edit)));
  await tester.pumpAndSettle();

  for (final m in modifiers) {
    await tester.sendKeyDownEvent(m);
  }
  await tester.sendKeyDownEvent(key);
  await tester.sendKeyUpEvent(key);
  for (final m in modifiers.reversed) {
    await tester.sendKeyUpEvent(m);
  }
  await tester.pumpAndSettle();

  await tester.tap(find.text(_l10n.actionSave));
  await tester.pumpAndSettle();
  await tester.tap(
    find.text(confirm ? _l10n.actionReassign : _l10n.actionCancel),
  );
  await tester.pumpAndSettle();
}

const _ctrlShift = [
  LogicalKeyboardKey.controlLeft,
  LogicalKeyboardKey.shiftLeft,
];
const _metaShift = [LogicalKeyboardKey.metaLeft, LogicalKeyboardKey.shiftLeft];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final report = Audit10Report(
    'keybinds',
    expectedIds: ['M15.1', 'M15.2', 'M15.3'],
  );
  tearDownAll(report.write);

  group('finding 15: keybind reassignment uses the conflict comparison', () {
    testWidgets('M15.1 modifier order: reassigning removes the other binding', (
      tester,
    ) async {
      final settings = await _settingsWith({
        'openFile': ['Shift+Ctrl+K'],
      });
      await _openDialog(tester, settings);

      await _reassign(
        tester,
        action: PlayerShortcutAction.playPause,
        modifiers: _ctrlShift,
        key: LogicalKeyboardKey.keyK,
        confirm: true,
      );

      expect(settings.keybinds['openFile'] ?? const <String>[], isEmpty);
      expect(settings.keybinds['playPause'], ['Ctrl+Shift+K']);
      report.pass('M15.1');
    });

    testWidgets(
      'M15.1 Meta versus Ctrl: reassigning removes the other binding',
      (tester) async {
        final settings = await _settingsWith({
          'openFile': ['Shift+Meta+K'],
        });
        await _openDialog(tester, settings);

        await _reassign(
          tester,
          action: PlayerShortcutAction.playPause,
          modifiers: _ctrlShift,
          key: LogicalKeyboardKey.keyK,
          confirm: true,
        );

        expect(settings.keybinds['openFile'] ?? const <String>[], isEmpty);
        expect(settings.keybinds['playPause'], ['Ctrl+Shift+K']);
        report.pass('M15.1');
      },
    );

    testWidgets('M15.2 only the same accelerator is removed', (tester) async {
      expect(
        PlayerShortcutsService.sameAccelerator('Shift+Ctrl+K', 'Ctrl+Shift+K'),
        isTrue,
      );
      expect(
        PlayerShortcutsService.sameAccelerator('Meta+K', 'Ctrl+K'),
        isTrue,
      );
      expect(
        PlayerShortcutsService.sameAccelerator('Ctrl+K', 'Shift+K'),
        isFalse,
      );
      expect(
        PlayerShortcutsService.sameAccelerator('Ctrl+Shift+K', 'Ctrl+Shift+L'),
        isFalse,
      );

      final settings = await _settingsWith({
        'openFile': ['Shift+Ctrl+K', 'Shift+K', 'Ctrl+Shift+L'],
      });
      await _openDialog(tester, settings);

      await _reassign(
        tester,
        action: PlayerShortcutAction.playPause,
        modifiers: _ctrlShift,
        key: LogicalKeyboardKey.keyK,
        confirm: true,
      );

      expect(settings.keybinds['openFile'], ['Shift+K', 'Ctrl+Shift+L']);
      expect(settings.keybinds['playPause'], ['Ctrl+Shift+K']);
      report.pass('M15.2');
    });

    testWidgets('M15.3 declining the reassignment changes no binding', (
      tester,
    ) async {
      final original = {
        'openFile': ['Shift+Ctrl+K'],
      };
      final settings = await _settingsWith(original);
      await _openDialog(tester, settings);

      await _reassign(
        tester,
        action: PlayerShortcutAction.playPause,
        modifiers: _metaShift,
        key: LogicalKeyboardKey.keyK,
        confirm: false,
      );

      expect(settings.keybinds, original);
      expect(find.byType(AlertDialog), findsOneWidget);
      report.pass('M15.3');
    });
  });
}
