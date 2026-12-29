import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/services/player_shortcuts_service.dart';
import 'package:dacx/services/settings_service.dart';
import 'package:dacx/widgets/keybinds_dialog.dart';

import '../support/audit13_report.dart';

/// Failure modes: `audit13_shortcut_reset.failures.md`.
final report = Audit13Report(
  'shortcut-reset',
  expectedIds: const ['M27.1', 'M27.2', 'M27.3', 'M27.4'],
);

final _l10n = lookupAppLocalizations(const Locale('en'));

Future<SettingsService> _open(
  WidgetTester tester,
  Map<String, List<String>> keybinds,
) async {
  SharedPreferences.setMockInitialValues({});
  final settings = SettingsService(await SharedPreferences.getInstance());
  settings.keybinds = keybinds;
  tester.view.physicalSize = const Size(1200, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () =>
              showKeybindsDialog(context: context, settings: settings),
          child: const Text('open'),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return settings;
}

Future<void> _reset(WidgetTester tester, PlayerShortcutAction action) async {
  final row = find.widgetWithText(
    ListTile,
    shortcutActionLabel(action, l10n: _l10n),
  );
  await tester.ensureVisible(row);
  await tester.tap(
    find.descendant(of: row, matching: find.byIcon(Icons.refresh)),
  );
  await tester.pumpAndSettle();
}

PlayerShortcutAction? _ownerOf(String key, SettingsService settings) {
  final owners = [
    for (final action in PlayerShortcutAction.values)
      if ((settings.keybinds[action.name] ??
              defaultKeybinds[action] ??
              const [])
          .contains(key))
        action,
  ];
  expect(owners.length, lessThanOrEqualTo(1), reason: '$key: $owners');
  return owners.firstOrNull;
}

const _play = PlayerShortcutAction.playPause;
const _mute = PlayerShortcutAction.toggleMute;

/// Mute took Space from Play/Pause, which moved to P.
const _moved = {
  'playPause': ['P'],
  'toggleMute': ['M', 'Space'],
};

void main() {
  tearDownAll(report.write);
  final question = find.text(_l10n.dialogKeybindConflictTitle);

  testWidgets('M27.1 M27.2 the reset asks, then moves the key', (tester) async {
    final settings = await _open(tester, _moved);
    await _reset(tester, _play);
    expect(question, findsOneWidget);
    report.pass('M27.1');

    await tester.tap(find.text(_l10n.actionReassign));
    await tester.pumpAndSettle();
    expect(_ownerOf('Space', settings), _play);
    expect(_ownerOf('M', settings), _mute);
    expect(_ownerOf('P', settings), isNull);
    report.pass('M27.2');
  });

  testWidgets('M27.3 cancel changes nothing', (tester) async {
    final settings = await _open(tester, _moved);
    await _reset(tester, _play);
    await tester.tap(find.text(_l10n.actionCancel));
    await tester.pumpAndSettle();
    expect(settings.keybinds, _moved);
    report.pass('M27.3');
  });

  testWidgets('M27.4 without a conflict it just resets', (tester) async {
    final settings = await _open(tester, const {
      'playPause': ['P'],
    });
    await _reset(tester, _play);
    expect(question, findsNothing);
    expect(_ownerOf('Space', settings), _play);
    expect(_ownerOf('P', settings), isNull);
    report.pass('M27.4');
  });
}
