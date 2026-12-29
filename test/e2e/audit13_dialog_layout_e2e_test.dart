import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/models/playable_source.dart';
import 'package:dacx/screens/settings_screen.dart';
import 'package:dacx/services/debug_log_service.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/player_shortcuts_service.dart';
import 'package:dacx/services/self_update_service.dart';
import 'package:dacx/services/settings_service.dart';
import 'package:dacx/services/update_service.dart';
import 'package:dacx/theme/window_visuals.dart';
import 'package:dacx/widgets/keybinds_dialog.dart';
import 'package:dacx/widgets/settings_row.dart';
import 'package:dacx/widgets/update_available_dialog.dart';
import 'package:dacx/widgets/update_progress_dialog.dart';

import '../support/audit13_report.dart';
import '../support/player_screen_harness.dart';

/// Failure modes: `audit13_dialog_layout.failures.md`.
final report = Audit13Report(
  'dialog-layout',
  expectedIds: [for (var i = 1; i <= 12; i++) 'M43.$i'],
);

const _sizes = [Size(480, 320), Size(640, 480), Size(900, 600)];
const _scales = [1.0, 1.25, 1.5, 1.75, 2.0, 2.25];

const _notes = '''
### Changes in `v1.1.1-beta.3`
- **Fix:** A first long entry that explains what was wrong with the seek bar and how it behaves now in every window mode.
- **Fix:** Another entry about the queue that is also rather long so that it needs to wrap in the dialog.
- **Update:** Third entry.
- **Fix:** Fourth entry.
- **Fix:** Fifth entry.
- **Fix:** Sixth entry.
- **Fix:** Seventh entry.
- **Fix:** Eighth entry.
''';

const _info = UpdateInfo(
  version: '1.1.1-beta.3',
  url: 'https://github.com/BurntToasters/Dacx/releases/tag/v1',
  notes: _notes,
  releaseUrl: 'https://github.com/BurntToasters/Dacx/releases/tag/v1',
);

const _longFailPath =
    '/private/var/folders/xx/yyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyy/'
    'T/dacx-update/Dacx.app/Contents/MacOS/thisisaverylongpathwithoutspaces';

final _l10n = lookupAppLocalizations(const Locale('en'));

class _FakeUpdate extends SelfUpdateService {
  _FakeUpdate({this.progress, this.result});

  final SelfUpdateProgress? progress;
  final SelfUpdateResult? result;

  @override
  Future<SelfUpdateResult> applyUpdate(
    UpdateInfo info, {
    void Function(SelfUpdateProgress)? onProgress,
  }) async {
    final p = progress;
    if (p != null) onProgress?.call(p);
    final r = result;
    if (r != null) return r;
    return Completer<SelfUpdateResult>().future;
  }
}

ThemeData _theme() {
  final scheme = ColorScheme.fromSeed(seedColor: Colors.blueGrey);
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    extensions: [
      WindowVisuals.fromScheme(scheme, blurEnabled: false, blurStrength: 0),
    ],
  );
}

const _packageInfoChannel = MethodChannel(
  'dev.fluttercommunity.plus/package_info',
);

int _packageInfoLookups = 0;
Duration _packageInfoDelay = Duration.zero;

void _mockPackageInfo() {
  PackageInfo.setMockInitialValues(
    appName: 'Dacx',
    packageName: 'run.rosie.dacx',
    version: '1.1.1',
    buildNumber: '1',
    buildSignature: '',
  );
}

void _installPackageInfoChannel({Duration delay = Duration.zero}) {
  _packageInfoLookups = 0;
  _packageInfoDelay = delay;
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_packageInfoChannel, (call) async {
        if (call.method != 'getAll') return null;
        _packageInfoLookups++;
        if (_packageInfoDelay > Duration.zero) {
          await Future<void>.delayed(_packageInfoDelay);
        }
        return <String, Object?>{
          'appName': 'Dacx',
          'packageName': 'run.rosie.dacx',
          'version': '1.1.1',
          'buildNumber': '1',
          'buildSignature': '',
        };
      });
  addTearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_packageInfoChannel, null);
    _packageInfoDelay = Duration.zero;
  });
}

void _viewport(WidgetTester tester, Size size, double scale) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

Future<void> _setViewport(WidgetTester tester, Size size, double scale) async {
  tester.view.physicalSize = size;
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  await tester.pump();
}

Future<
  ({SettingsService settings, DebugLogService debugLog, UpdateService updates})
>
_services() async {
  _mockPackageInfo();
  final created = await PlayerScreenHarness.createServices();
  addTearDown(created.settings.dispose);
  return created;
}

Widget _hostApp({required Widget home}) {
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    theme: _theme(),
    home: home,
  );
}

Future<UpdateService> _pumpDialogHost(
  WidgetTester tester, {
  Size size = const Size(900, 600),
  double scale = 1.0,
}) async {
  _viewport(tester, size, scale);
  final services = await _services();
  await tester.pumpWidget(
    _hostApp(home: const Scaffold(body: SizedBox.expand())),
  );
  await tester.pumpAndSettle();
  return services.updates;
}

Future<SettingsService> _pumpSettings(
  WidgetTester tester, {
  Size size = const Size(900, 700),
  double scale = 1.0,
}) async {
  _viewport(tester, size, scale);
  final services = await _services();
  await tester.pumpWidget(
    _hostApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => SettingsScreen(
                    settings: services.settings,
                    debugLog: services.debugLog,
                    updateService: services.updates,
                    onEditKeybinds: () => unawaited(
                      showKeybindsDialog(
                        context: context,
                        settings: services.settings,
                      ),
                    ),
                  ),
                ),
              );
            },
            child: const Text('Open settings'),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('Open settings'));
  await tester.pumpAndSettle();
  expect(find.byType(SettingsScreen), findsOneWidget);
  return services.settings;
}

BuildContext _dialogCtx(WidgetTester tester) =>
    tester.element(find.byType(Scaffold).first);

AppLocalizations _settingsL10n(WidgetTester tester) =>
    AppLocalizations.of(tester.element(find.byType(SettingsScreen)));

Future<void> _escape(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  await tester.pumpAndSettle();
}

Rect _viewRect(WidgetTester tester) {
  final size = tester.view.physicalSize / tester.view.devicePixelRatio;
  return Offset.zero & size;
}

void _expectNoOverflow(WidgetTester tester, String reason) {
  expect(tester.takeException(), isNull, reason: reason);
}

void _expectInside(WidgetTester tester, Finder finder, String reason) {
  expect(finder, findsWidgets, reason: reason);
  final view = _viewRect(tester);
  for (final element in finder.evaluate()) {
    final box = element.renderObject! as RenderBox;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    expect(rect.left, greaterThanOrEqualTo(view.left - 0.5), reason: reason);
    expect(rect.top, greaterThanOrEqualTo(view.top - 0.5), reason: reason);
    expect(rect.right, lessThanOrEqualTo(view.right + 0.5), reason: reason);
    expect(rect.bottom, lessThanOrEqualTo(view.bottom + 0.5), reason: reason);
  }
}

Future<void> _scrollDialogContent(WidgetTester tester) async {
  final dialog = find.byType(AlertDialog);
  if (dialog.evaluate().isEmpty) return;
  final scrollables = find.descendant(
    of: dialog,
    matching: find.byType(Scrollable),
  );
  for (final element in scrollables.evaluate()) {
    await tester.drag(
      find.byWidget(element.widget),
      const Offset(0, -400),
      warnIfMissed: false,
    );
    await tester.pump();
    await tester.drag(
      find.byWidget(element.widget),
      const Offset(0, 400),
      warnIfMissed: false,
    );
    await tester.pump();
  }
}

Future<void> _closeDialogs(WidgetTester tester) async {
  Navigator.of(
    _dialogCtx(tester),
    rootNavigator: true,
  ).popUntil((route) => route.isFirst);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _openAvailable(WidgetTester tester, UpdateService updates) async {
  unawaited(
    showUpdateAvailableDialog(
      context: _dialogCtx(tester),
      info: _info,
      updateService: updates,
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _openProgress(WidgetTester tester) async {
  unawaited(
    showDialog<void>(
      context: _dialogCtx(tester),
      barrierDismissible: false,
      builder: (_) => UpdateProgressDialog(
        info: _info,
        onManualDownload: () {},
        cancelSupported: true,
        service: _FakeUpdate(
          progress: const SelfUpdateProgress(30000000, 66000000),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

Future<void> _openFailed(WidgetTester tester) async {
  unawaited(
    showDialog<void>(
      context: _dialogCtx(tester),
      barrierDismissible: false,
      builder: (_) => UpdateProgressDialog(
        info: _info,
        onManualDownload: () {},
        service: _FakeUpdate(
          result: const SelfUpdateResult(
            SelfUpdateOutcome.gatekeeperRejected,
            message: _longFailPath,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _checkDialogGrid(
  WidgetTester tester, {
  required Future<void> Function() open,
  required List<Finder> buttons,
  required String label,
}) async {
  for (final size in _sizes) {
    for (final scale in _scales) {
      await _setViewport(tester, size, scale);
      await open();
      final tag = '$label ${size.width.toInt()}x${size.height.toInt()} @$scale';
      _expectNoOverflow(tester, tag);
      await _scrollDialogContent(tester);
      _expectNoOverflow(tester, '$tag after scroll');
      for (final button in buttons) {
        _expectInside(tester, button, tag);
      }
      await _closeDialogs(tester);
    }
  }
}

Future<void> _openLicenses(WidgetTester tester) async {
  final l10n = _settingsL10n(tester);
  await tester.scrollUntilVisible(
    find.text(l10n.settingsOpenSourceLicenses),
    300,
    scrollable: find
        .descendant(
          of: find.byType(SettingsScreen),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text(l10n.settingsOpenSourceLicenses));
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  await tester.pumpAndSettle();
  expect(find.byType(LicensePage), findsOneWidget);
}

Finder _settingsScrollable() => find
    .descendant(
      of: find.byType(SettingsScreen),
      matching: find.byType(Scrollable),
    )
    .first;

Future<void> _scrollSettings(WidgetTester tester) async {
  final list = find.descendant(
    of: find.byType(SettingsScreen),
    matching: find.byType(ListView),
  );
  if (list.evaluate().isEmpty) return;
  for (var i = 0; i < 16; i++) {
    _expectNoOverflow(tester, 'settings page $i');
    await tester.drag(list.first, const Offset(0, -240));
    await tester.pump();
  }
  _expectNoOverflow(tester, 'settings end');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(PlayerScreenHarness.installChannelMocks);
  tearDown(PlayerScreenHarness.uninstallChannelMocks);
  tearDown(LicenseRegistry.reset);
  tearDownAll(report.write);

  testWidgets('M43.12 About keeps the version across rebuilds', (tester) async {
    _installPackageInfoChannel(delay: const Duration(seconds: 2));
    _viewport(tester, const Size(900, 1200), 1.0);
    final services = await PlayerScreenHarness.createServices();
    addTearDown(services.settings.dispose);
    await tester.pumpWidget(
      _hostApp(
        home: SettingsScreen(
          settings: services.settings,
          debugLog: services.debugLog,
          updateService: services.updates,
        ),
      ),
    );
    await tester.pump();
    final l10n = _settingsL10n(tester);
    await tester.scrollUntilVisible(
      find.text(l10n.settingsAboutDacx),
      300,
      scrollable: _settingsScrollable(),
    );
    await tester.pump();
    expect(find.text(l10n.settingsAboutDacx), findsOneWidget);

    services.settings.autoPlay = !services.settings.autoPlay;
    await tester.pump();
    expect(find.text(l10n.settingsAboutDacx), findsOneWidget);

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text(l10n.settingsAboutVersion('...')), findsNothing);
    final versionLine = find.textContaining('Version ');
    expect(versionLine, findsOneWidget);
    final shown = tester.widget<Text>(versionLine).data;
    expect(_packageInfoLookups, 1);

    services.settings.autoPlay = !services.settings.autoPlay;
    await tester.pump();
    expect(find.text(l10n.settingsAboutVersion('...')), findsNothing);
    expect(tester.widget<Text>(find.textContaining('Version ')).data, shown);
    expect(_packageInfoLookups, 1);
    report.pass('M43.12');
  });

  testWidgets('M43.1 update available stays inside the window', (tester) async {
    final updates = await _pumpDialogHost(tester);
    await _checkDialogGrid(
      tester,
      open: () => _openAvailable(tester, updates),
      buttons: [
        find.byKey(const Key('update-available-later')),
        find.byKey(const Key('update-available-confirm')),
      ],
      label: 'available',
    );
    report.pass('M43.1');
  });

  testWidgets('M43.2 download progress stays inside the window', (
    tester,
  ) async {
    await _pumpDialogHost(tester);
    await _checkDialogGrid(
      tester,
      open: () => _openProgress(tester),
      buttons: [find.byKey(const Key('update-cancel-button'))],
      label: 'progress',
    );
    report.pass('M43.2');
  });

  testWidgets('M43.3 failed update stays inside the window', (tester) async {
    await _pumpDialogHost(tester);
    await _checkDialogGrid(
      tester,
      open: () => _openFailed(tester),
      buttons: [
        find.widgetWithText(TextButton, _l10n.updateDialogDownloadManually),
        find.widgetWithText(TextButton, _l10n.actionClose),
      ],
      label: 'failed',
    );
    report.pass('M43.3');
  });

  testWidgets('M43.4 normal size keeps the current dialog chrome', (
    tester,
  ) async {
    final updates = await _pumpDialogHost(tester, size: const Size(900, 600));
    await _openAvailable(tester, updates);
    expect(
      find.text(_l10n.snackUpdateAvailable(_info.version)),
      findsOneWidget,
    );
    expect(find.text(_l10n.updateWhatsNewTitle), findsOneWidget);
    expect(find.byKey(const Key('update-whats-new-list')), findsOneWidget);
    expect(find.byKey(const Key('update-available-later')), findsOneWidget);
    expect(find.byKey(const Key('update-available-confirm')), findsOneWidget);
    _expectNoOverflow(tester, 'available normal');
    await _closeDialogs(tester);

    await _openProgress(tester);
    expect(
      find.text(_l10n.updateDialogInstallingTitle(_info.version)),
      findsOneWidget,
    );
    expect(find.byKey(const Key('update-cancel-button')), findsOneWidget);
    _expectNoOverflow(tester, 'progress normal');
    await _closeDialogs(tester);

    await _openFailed(tester);
    expect(find.text(_l10n.updateDialogFailedTitle), findsOneWidget);
    expect(find.text(_l10n.updateDialogDownloadManually), findsOneWidget);
    expect(find.text(_l10n.actionClose), findsOneWidget);
    _expectNoOverflow(tester, 'failed normal');
    report.pass('M43.4');
  });

  testWidgets('M43.5 M43.6 Escape leaves licences then Settings', (
    tester,
  ) async {
    await _pumpSettings(tester, size: const Size(1000, 800));
    await _openLicenses(tester);

    await _escape(tester);
    expect(find.byType(LicensePage), findsNothing);
    expect(find.byType(SettingsScreen), findsOneWidget);
    report.pass('M43.5');

    await _escape(tester);
    expect(find.byType(SettingsScreen), findsNothing);
    expect(find.text('Open settings'), findsOneWidget);
    report.pass('M43.6');
  });

  testWidgets('M43.7 Escape works after a click into licences', (tester) async {
    await _pumpSettings(tester, size: const Size(1000, 800));
    await _openLicenses(tester);
    await tester.tap(find.byType(LicensePage));
    await tester.pump();
    await _escape(tester);
    expect(find.byType(LicensePage), findsNothing);
    expect(find.byType(SettingsScreen), findsOneWidget);
    report.pass('M43.7');
  });

  testWidgets('M43.8 Escape leaves a package licence one level at a time', (
    tester,
  ) async {
    LicenseRegistry.addLicense(() async* {
      yield const LicenseEntryWithLineBreaks([
        'dacx_layout_test',
      ], 'Layout test license.');
    });
    await _pumpSettings(tester, size: const Size(640, 800));
    await _openLicenses(tester);

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();

    final package = find.descendant(
      of: find.byType(LicensePage),
      matching: find.byType(ListTile),
    );
    if (package.evaluate().isEmpty) {
      await tester.drag(
        find
            .descendant(
              of: find.byType(LicensePage),
              matching: find.byType(Scrollable),
            )
            .first,
        const Offset(0, -300),
      );
      await tester.pumpAndSettle();
    }
    expect(package, findsWidgets);
    await tester.ensureVisible(package.first);
    await tester.tap(package.first);
    await tester.pumpAndSettle();
    expect(find.textContaining('license'), findsWidgets);

    await _escape(tester);
    expect(find.byType(LicensePage), findsOneWidget);
    expect(find.byType(SettingsScreen, skipOffstage: false), findsOneWidget);
    expect(package, findsWidgets);

    await _escape(tester);
    expect(find.byType(LicensePage), findsNothing);
    expect(find.byType(SettingsScreen), findsOneWidget);
    report.pass('M43.8');
  });

  testWidgets('M43.9 Settings does not overflow', (tester) async {
    await _pumpSettings(tester, size: const Size(480, 320));
    for (final size in _sizes) {
      for (final scale in _scales) {
        await _setViewport(tester, size, scale);
        await tester.pump();
        final tag =
            'settings ${size.width.toInt()}x${size.height.toInt()} @$scale';
        _expectNoOverflow(tester, tag);
        await _scrollSettings(tester);
        await tester.drag(
          find
              .descendant(
                of: find.byType(SettingsScreen),
                matching: find.byType(ListView),
              )
              .first,
          const Offset(0, 4000),
        );
        await tester.pump();
      }
    }
    report.pass('M43.9');
  });

  testWidgets('M43.10 wide Settings rows stay on one line at scale 1', (
    tester,
  ) async {
    _viewport(tester, const Size(900, 700), 1.0);
    const titleKey = Key('switch-row-title');
    await tester.pumpWidget(
      _hostApp(
        home: Scaffold(
          body: SettingsRow(
            title: const Text(
              'Allow extra windows for this long settings title',
              key: titleKey,
            ),
            control: Switch(value: false, onChanged: (_) {}),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final switchRow = tester.getRect(find.byType(SettingsRow));
    final switchControl = tester.getRect(find.byType(Switch));
    final switchTitle = tester.getRect(find.byKey(titleKey));
    expect(switchRow.width, closeTo(900, 0.5));
    expect(switchControl.right, closeTo(switchRow.right - 16, 1.0));
    expect(switchTitle.height, lessThan(30));
    expect(
      switchTitle.width,
      greaterThan(switchRow.width / 2),
      reason: 'text should get the remaining width',
    );
    expect(switchControl.left, greaterThanOrEqualTo(switchTitle.right));

    await _pumpSettings(tester, size: const Size(900, 700), scale: 1.0);
    final l10n = _settingsL10n(tester);
    await tester.scrollUntilVisible(
      find.text(l10n.settingsLoopMode),
      300,
      scrollable: _settingsScrollable(),
    );
    await tester.pumpAndSettle();
    final row = find.ancestor(
      of: find.text(l10n.settingsLoopMode),
      matching: find.byType(SettingsRow),
    );
    final title = tester.getRect(find.text(l10n.settingsLoopMode));
    final control = tester.getRect(
      find.descendant(
        of: row,
        matching: find.byType(SegmentedButton<LoopMode>),
      ),
    );
    final rowRect = tester.getRect(row);
    expect(control.left, greaterThanOrEqualTo(title.right));
    expect(control.top, lessThan(title.bottom));
    expect(control.bottom, greaterThan(title.top));
    expect(control.right, closeTo(rowRect.right - 16, 1.0));
    report.pass('M43.10');
  });

  testWidgets('M43.11 multiple-windows hint follows the new shortcut', (
    tester,
  ) async {
    final settings = await _pumpSettings(tester, size: const Size(1000, 900));
    final l10n = _settingsL10n(tester);
    await tester.scrollUntilVisible(
      find.text(l10n.settingsAllowMultipleWindows),
      300,
      scrollable: _settingsScrollable(),
    );
    await tester.pumpAndSettle();
    final before = PlayerShortcutsService.displayHint(
      settings,
      PlayerShortcutAction.newWindow,
    );
    expect(before, isNotNull);
    expect(
      find.text(l10n.settingsAllowMultipleWindowsSubtitleWithShortcut(before!)),
      findsOneWidget,
    );

    await tester.scrollUntilVisible(
      find.text(l10n.settingsKeyboardShortcuts),
      300,
      scrollable: _settingsScrollable(),
    );
    await tester.tap(find.text(l10n.settingsKeyboardShortcuts));
    await tester.pumpAndSettle();
    expect(find.text(l10n.dialogKeyboardShortcutsTitle), findsWidgets);
    expect(find.text(l10n.actionClose), findsOneWidget);

    final row = find.widgetWithText(
      ListTile,
      shortcutActionLabel(PlayerShortcutAction.newWindow, l10n: l10n),
    );
    await tester.scrollUntilVisible(
      row,
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(
      find.descendant(of: row, matching: find.byIcon(Icons.edit)),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyW);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyW);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.actionSave));
    await tester.pumpAndSettle();
    if (find.text(l10n.actionReassign).evaluate().isNotEmpty) {
      await tester.tap(find.text(l10n.actionReassign));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text(l10n.actionClose).last);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);

    final after = PlayerShortcutsService.displayHint(
      settings,
      PlayerShortcutAction.newWindow,
    );
    expect(after, isNotNull);
    expect(after, isNot(before));
    await tester.scrollUntilVisible(
      find.text(l10n.settingsAllowMultipleWindows),
      -300,
      scrollable: _settingsScrollable(),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(l10n.settingsAllowMultipleWindowsSubtitleWithShortcut(after!)),
      findsOneWidget,
    );
    expect(
      find.text(l10n.settingsAllowMultipleWindowsSubtitleWithShortcut(before)),
      findsNothing,
    );
    report.pass('M43.11');
  });

  testWidgets('Settings opens from the player', (tester) async {
    PlayerScreenHarness.configureDesktopViewport(tester);
    final services = await _services();
    await tester.pumpWidget(
      PlayerScreenHarness.wrap(
        settings: services.settings,
        debugLog: services.debugLog,
        updates: services.updates,
        playerService: HeadlessPlayerService(),
        headlessMediaSurface: true,
        initialLoadedSource: PlayableSource.file('/media/song.mp3'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.comma);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsOneWidget);
  });
}
