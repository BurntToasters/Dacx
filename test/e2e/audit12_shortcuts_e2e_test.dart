import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/screens/player/player_shortcut_dispatcher.dart';
import 'package:dacx/services/player_shortcuts_service.dart';
import 'package:dacx/services/settings_service.dart';
import 'package:dacx/widgets/keybinds_dialog.dart';

import '../support/audit12_report.dart';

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

KeyEvent _down(LogicalKeyboardKey key) => KeyDownEvent(
  physicalKey: PhysicalKeyboardKey.keyA,
  logicalKey: key,
  timeStamp: Duration.zero,
);

PlayerShortcutAction? _resolve(
  LogicalKeyboardKey key, {
  bool ctrl = false,
  bool shift = false,
  bool alt = false,
  Map<String, List<String>>? custom,
}) {
  return PlayerShortcutsService.resolve(
    event: _down(key),
    hasMedia: true,
    isMetaPressed: false,
    isControlPressed: ctrl,
    isShiftPressed: shift,
    isAltPressed: alt,
    customBindings: custom,
  );
}

/// Shows a button that opens [captureKeybind] and records each result.
Future<void> _pumpCaptureHost(
  WidgetTester tester,
  List<String?> results,
) async {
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
              onPressed: () async => results.add(await captureKeybind(context)),
              child: const Text('open-capture'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open-capture'));
  await tester.pumpAndSettle();
}

Future<void> _openKeybinds(
  WidgetTester tester,
  SettingsService settings,
) async {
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

Future<void> _tap(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  LogicalKeyboardKey? modifier,
  PhysicalKeyboardKey? physicalKey,
}) async {
  if (modifier != null) await tester.sendKeyDownEvent(modifier);
  await tester.sendKeyEvent(key, physicalKey: physicalKey);
  if (modifier != null) await tester.sendKeyUpEvent(modifier);
  await tester.pumpAndSettle();
}

TextButton _saveButton(WidgetTester tester) => tester.widget<TextButton>(
  find.widgetWithText(TextButton, _l10n.actionSave),
);

bool _saveFocused() {
  final ctx = FocusManager.instance.primaryFocus?.context;
  if (ctx == null) return false;
  final button = ctx.findAncestorWidgetOfExactType<TextButton>();
  return button != null && (button.child as Text).data == _l10n.actionSave;
}

Future<void> _cancelCapture(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(TextButton, _l10n.actionCancel));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final report = Audit12Report(
    'shortcuts',
    expectedIds: ['M2.1', 'M2.2', 'M2.3', 'M2.4', 'M2.5', 'M2.6'],
  );
  tearDownAll(report.write);

  setUp(() {
    PlayerShortcutsService.captureInProgress = false;
  });

  group('audit 12 P2 shortcuts', () {
    test(
      'M2.1 default bindings ignore Alt; custom Alt bindings still match',
      () {
        expect(_resolve(LogicalKeyboardKey.keyF, alt: true), isNull);
        expect(_resolve(LogicalKeyboardKey.space, alt: true), isNull);
        expect(
          _resolve(LogicalKeyboardKey.keyO, ctrl: true, alt: true),
          isNull,
        );
        expect(
          _resolve(LogicalKeyboardKey.keyF),
          PlayerShortcutAction.toggleFullscreen,
        );
        expect(
          _resolve(
            LogicalKeyboardKey.keyF,
            alt: true,
            custom: const {
              'toggleFullscreen': ['Alt+F'],
            },
          ),
          PlayerShortcutAction.toggleFullscreen,
        );
        expect(
          PlayerShortcutsService.resolveAdvanced(
            event: _down(LogicalKeyboardKey.keyL),
            isMetaPressed: false,
            isControlPressed: false,
            isShiftPressed: false,
            isAltPressed: true,
          ),
          isNull,
        );
        expect(
          PlayerShortcutsService.resolveAdvanced(
            event: _down(LogicalKeyboardKey.keyL),
            isMetaPressed: false,
            isControlPressed: false,
            isShiftPressed: false,
          ),
          PlayerShortcutAction.cycleAdvancedLoop,
        );
        report.pass('M2.1');
      },
    );

    testWidgets('M2.2 during key capture Ctrl+, and Space run no action', (
      tester,
    ) async {
      final settings = await _settingsWith(const {});
      final actions = <PlayerShortcutAction>[];
      final dispatcher = PlayerShortcutDispatcher(
        settings: settings,
        isActive: () => true,
        routeIsCurrent: () => true,
        hasMedia: () => true,
        isEndDrawerOpen: () => false,
        onEscape: () => KeyEventResult.ignored,
        onShowHelp: () {},
        onAction: (action) {
          actions.add(action);
          return KeyEventResult.handled;
        },
      )..attach();
      addTearDown(dispatcher.dispose);
      final results = <String?>[];
      await _pumpCaptureHost(tester, results);

      await _tap(
        tester,
        LogicalKeyboardKey.comma,
        modifier: LogicalKeyboardKey.controlLeft,
      );
      await _tap(tester, LogicalKeyboardKey.space);
      expect(actions, isEmpty);
      expect(find.byType(AlertDialog), findsOneWidget);

      await _cancelCapture(tester);
      expect(results, [null]);

      await _tap(
        tester,
        LogicalKeyboardKey.comma,
        modifier: LogicalKeyboardKey.controlLeft,
      );
      expect(actions, [PlayerShortcutAction.openSettings]);
      report.pass('M2.2');
    });

    testWidgets('M2.3 Tab, Enter and Numpad Enter are never recorded', (
      tester,
    ) async {
      final results = <String?>[];
      for (final key in [
        LogicalKeyboardKey.tab,
        LogicalKeyboardKey.enter,
        LogicalKeyboardKey.numpadEnter,
      ]) {
        await _pumpCaptureHost(tester, results);
        await _tap(tester, key);
        expect(find.text(_l10n.keyCaptureWaiting), findsOneWidget);
        expect(_saveButton(tester).onPressed, isNull);
        await _cancelCapture(tester);
      }
      expect(results, [null, null, null]);
      report.pass('M2.3');
    });

    testWidgets('M2.3 Save is reachable from the keyboard after a capture', (
      tester,
    ) async {
      final results = <String?>[];
      await _pumpCaptureHost(tester, results);
      await _tap(tester, LogicalKeyboardKey.keyK);
      expect(_saveButton(tester).onPressed, isNotNull);
      for (var i = 0; i < 4 && !_saveFocused(); i++) {
        await _tap(tester, LogicalKeyboardKey.tab);
      }
      expect(_saveFocused(), isTrue);
      await _tap(tester, LogicalKeyboardKey.enter);
      expect(results, ['K']);
      report.pass('M2.3');
    });

    testWidgets('M2.4 F1 and ? are not recorded and show the reserved notice', (
      tester,
    ) async {
      final results = <String?>[];
      await _pumpCaptureHost(tester, results);

      await _tap(tester, LogicalKeyboardKey.f1);
      expect(find.text(_l10n.keyCaptureReserved), findsOneWidget);
      expect(_saveButton(tester).onPressed, isNull);

      await tester.sendKeyEvent(
        LogicalKeyboardKey.question,
        physicalKey: PhysicalKeyboardKey.slash,
        platform: 'macos',
      );
      await tester.pumpAndSettle();
      expect(find.text(_l10n.keyCaptureReserved), findsOneWidget);
      expect(_saveButton(tester).onPressed, isNull);

      await _tap(
        tester,
        LogicalKeyboardKey.slash,
        modifier: LogicalKeyboardKey.shiftLeft,
      );
      expect(find.text(_l10n.keyCaptureReserved), findsOneWidget);
      expect(_saveButton(tester).onPressed, isNull);

      await _cancelCapture(tester);
      expect(results, [null]);
      report.pass('M2.4');
    });

    test('M2.5 displayHint reads custom bindings and uses Mac symbols only on request', () async {
      final settings = await _settingsWith({
        'openFile': ['Shift+Meta+K'],
      });
      const action = PlayerShortcutAction.openFile;
      expect(
        PlayerShortcutsService.displayHint(
          settings,
          action,
          useMacSymbols: true,
        ),
        '⇧⌘K',
      );
      expect(
        PlayerShortcutsService.displayHint(
          settings,
          action,
          useMacSymbols: false,
        ),
        'Shift+Ctrl+K',
      );

      settings.keybinds = const {};
      expect(
        PlayerShortcutsService.displayHint(
          settings,
          action,
          useMacSymbols: true,
        ),
        '⌘O',
      );
      expect(
        PlayerShortcutsService.displayHint(
          settings,
          action,
          useMacSymbols: false,
        ),
        'Ctrl+O',
      );
      expect(
        PlayerShortcutsService.displayHint(settings, action),
        PlayerShortcutsService.formatAcceleratorForDisplay(
          'Ctrl+O',
          useMacSymbols: Platform.isMacOS,
        ),
      );

      settings.keybinds = const {'openFile': <String>[]};
      expect(
        PlayerShortcutsService.displayHint(
          settings,
          action,
          useMacSymbols: true,
        ),
        isNull,
      );
      report.pass('M2.5');
    });

    testWidgets('M2.6 captureInProgress is true while open and reset on Save', (
      tester,
    ) async {
      final results = <String?>[];
      await _pumpCaptureHost(tester, results);
      expect(PlayerShortcutsService.captureInProgress, isTrue);
      await _tap(tester, LogicalKeyboardKey.keyK);
      await tester.tap(find.widgetWithText(TextButton, _l10n.actionSave));
      await tester.pumpAndSettle();
      expect(PlayerShortcutsService.captureInProgress, isFalse);
      expect(results, ['K']);
      report.pass('M2.6');
    });

    testWidgets('M2.6 captureInProgress is reset on Cancel', (tester) async {
      final results = <String?>[];
      await _pumpCaptureHost(tester, results);
      expect(PlayerShortcutsService.captureInProgress, isTrue);
      await _cancelCapture(tester);
      expect(PlayerShortcutsService.captureInProgress, isFalse);
      expect(results, [null]);
      report.pass('M2.6');
    });

    testWidgets('M2.6 captureInProgress is reset on Escape', (tester) async {
      final results = <String?>[];
      await _pumpCaptureHost(tester, results);
      await _tap(tester, LogicalKeyboardKey.escape);
      expect(PlayerShortcutsService.captureInProgress, isFalse);
      expect(results, [null]);
      report.pass('M2.6');
    });

    testWidgets('M2.6 captureInProgress is reset on barrier dismiss', (
      tester,
    ) async {
      final results = <String?>[];
      await _pumpCaptureHost(tester, results);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(PlayerShortcutsService.captureInProgress, isFalse);
      expect(results, [null]);
      report.pass('M2.6');
    });

    testWidgets('F38 a window under 420 px high uses a 12 px vertical inset', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(480, 320);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final settings = await _settingsWith(const {});
      await _openKeybinds(tester, settings);
      expect(
        tester.widget<AlertDialog>(find.byType(AlertDialog)).insetPadding,
        const EdgeInsets.symmetric(horizontal: 40, vertical: 12),
      );
      report.pass('F38');
    });

    testWidgets('F38 two rows at 480x320 are fully inside the list', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(480, 320);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final settings = await _settingsWith(const {});
      await _openKeybinds(tester, settings);
      expect(find.byType(ListTile), findsAtLeastNWidgets(2));
      final list = tester.getRect(find.byType(ListView));
      for (var i = 0; i < 2; i++) {
        final row = tester.getRect(find.byType(ListTile).at(i));
        expect(row.top, greaterThanOrEqualTo(list.top), reason: 'row $i top');
        expect(
          row.bottom,
          lessThanOrEqualTo(list.bottom),
          reason: 'row $i bottom',
        );
      }
      report.pass('F38');
    });

    testWidgets('F38 a tall window keeps the 24 px vertical inset', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final settings = await _settingsWith(const {});
      await _openKeybinds(tester, settings);
      expect(
        tester.widget<AlertDialog>(find.byType(AlertDialog)).insetPadding,
        const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
      );
      report.pass('F38');
    });
  });
}
