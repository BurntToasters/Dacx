import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dacx/models/playable_source.dart';
import 'package:dacx/screens/settings_screen.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/settings_service.dart';

import '../support/audit13_report.dart';
import '../support/player_screen_harness.dart';

final report = Audit13Report(
  'dialog-focus',
  expectedIds: [for (var i = 1; i <= 6; i++) 'M40.$i'],
);

const _urlField = Key('open-url-text-field');
const _song = '/audit/song.mp3';

Future<void> _emitWindow(String eventName) {
  return TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        PlayerScreenHarness.windowManagerChannel.name,
        PlayerScreenHarness.windowManagerChannel.codec.encodeMethodCall(
          MethodCall('onEvent', {'eventName': eventName}),
        ),
        (_) {},
      );
}

Future<void> _settle(WidgetTester tester, {int steps = 8}) async {
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _press(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  bool ctrl = false,
}) async {
  if (ctrl) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(key);
  if (ctrl) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
}

bool _editableHasFocus() {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return false;
  return context.findAncestorStateOfType<EditableTextState>() != null ||
      context.widget is EditableText;
}

class _Rig {
  _Rig(this.tester, this.player, this.settings);

  final WidgetTester tester;
  final HeadlessPlayerService player;
  final SettingsService settings;

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    await settings.flushPendingWrites();
  }
}

Future<_Rig> _start(WidgetTester tester) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices();
  final player = HeadlessPlayerService();
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: services.debugLog,
      updates: services.updates,
      playerService: player,
      headlessMediaSurface: true,
      initialLoadedSource: PlayableSource.file(_song),
    ),
  );
  await _settle(tester);
  player.emitPlaying(true);
  await _settle(tester);
  return _Rig(tester, player, services.settings);
}

Future<void> _switchAwayAndBack(WidgetTester tester, String order) async {
  if (order != 'focusOnly') {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  }
  await _emitWindow('blur');
  await tester.pump();
  if (order == 'lifecycleFirst') {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }
  await _emitWindow('focus');
  if (order == 'eventFirst') {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(report.write);

  setUp(PlayerScreenHarness.installChannelMocks);
  tearDown(() {
    PlayerScreenHarness.uninstallChannelMocks();
  });

  testWidgets('M40.1 Open URL keeps the keyboard after a window switch', (
    tester,
  ) async {
    for (final order in ['focusOnly', 'lifecycleFirst', 'eventFirst']) {
      final rig = await _start(tester);
      await _press(tester, LogicalKeyboardKey.keyU, ctrl: true);
      await tester.pumpAndSettle();
      expect(find.byKey(_urlField), findsOneWidget, reason: order);
      await tester.tap(find.byKey(_urlField));
      await tester.pump();
      expect(_editableHasFocus(), isTrue, reason: order);

      await _switchAwayAndBack(tester, order);
      expect(find.byKey(_urlField), findsOneWidget, reason: order);
      expect(_editableHasFocus(), isTrue, reason: '$order text field');

      final volume = rig.settings.volume;
      await _press(tester, LogicalKeyboardKey.keyM);
      await tester.pump();
      expect(rig.settings.volume, volume, reason: '$order M');

      await _press(tester, LogicalKeyboardKey.keyF);
      await tester.pump(const Duration(milliseconds: 50));
      expect(PlayerScreenHarness.fullscreenCalls, isEmpty, reason: '$order F');

      await _press(tester, LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(_urlField), findsNothing, reason: '$order Escape');
      await rig.close();
    }
    report.pass('M40.1');
  });

  testWidgets('M40.2 Settings keeps the keyboard after a window switch', (
    tester,
  ) async {
    for (final order in ['focusOnly', 'lifecycleFirst', 'eventFirst']) {
      final rig = await _start(tester);
      await _press(tester, LogicalKeyboardKey.comma, ctrl: true);
      await tester.pumpAndSettle();
      expect(find.byType(SettingsScreen), findsOneWidget, reason: order);

      await _switchAwayAndBack(tester, order);
      expect(find.byType(SettingsScreen), findsOneWidget, reason: order);

      final volume = rig.settings.volume;
      await _press(tester, LogicalKeyboardKey.keyM);
      await tester.pump();
      expect(rig.settings.volume, volume, reason: '$order M');

      await _press(tester, LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(
        find.byType(SettingsScreen),
        findsNothing,
        reason: '$order Escape',
      );
      await rig.close();
    }
    report.pass('M40.2');
  });

  testWidgets('M40.3 with nothing on top the player gets the keyboard back', (
    tester,
  ) async {
    final rig = await _start(tester);
    await _switchAwayAndBack(tester, 'lifecycleFirst');
    final volume = rig.settings.volume;
    await _press(tester, LogicalKeyboardKey.keyM);
    await tester.pump();
    expect(rig.settings.volume, isNot(volume));
    report.pass('M40.3');
    await rig.close();
  });

  testWidgets(
    'M40.4 restoreFocus from a picker or hidden chrome leaves a dialog on top',
    (tester) async {
      final rig = await _start(tester);
      await _press(tester, LogicalKeyboardKey.keyU, ctrl: true);
      await tester.pumpAndSettle();
      expect(find.byKey(_urlField), findsOneWidget);

      PlayerScreenHarness.filePickerPaths = const [];
      await _press(tester, LogicalKeyboardKey.keyO, ctrl: true);
      await _settle(tester);
      expect(find.byKey(_urlField), findsOneWidget);

      final volume = rig.settings.volume;
      await _press(tester, LogicalKeyboardKey.keyM);
      await tester.pump();
      expect(rig.settings.volume, volume);
      await _press(tester, LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(_urlField), findsNothing);

      await _press(tester, LogicalKeyboardKey.keyF);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(PlayerScreenHarness.fullscreenCalls, isNotEmpty);
      await tester.pump(const Duration(seconds: 4));
      await _press(tester, LogicalKeyboardKey.keyU, ctrl: true);
      await tester.pumpAndSettle();
      expect(find.byKey(_urlField), findsOneWidget);
      await _press(tester, LogicalKeyboardKey.keyM);
      await tester.pump();
      expect(rig.settings.volume, volume);
      await _press(tester, LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(_urlField), findsNothing);
      report.pass('M40.4');
      await rig.close();
    },
  );

  testWidgets('M40.5 I twice opens one Media info dialog', (tester) async {
    final rig = await _start(tester);
    await _press(tester, LogicalKeyboardKey.keyI);
    await _press(tester, LogicalKeyboardKey.keyI);
    await tester.pumpAndSettle();
    expect(find.text('Media info'), findsOneWidget);
    expect(find.byType(AlertDialog), findsOneWidget);

    await _press(tester, LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Media info'), findsNothing);

    await _press(tester, LogicalKeyboardKey.keyI);
    await tester.pumpAndSettle();
    expect(find.text('Media info'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    await _press(tester, LogicalKeyboardKey.keyI);
    await tester.pump();
    await rig.close();
    final afterFail = await _start(tester);
    await _press(tester, LogicalKeyboardKey.keyI);
    await tester.pumpAndSettle();
    expect(find.text('Media info'), findsOneWidget);
    report.pass('M40.5');
    await afterFail.close();
  });

  testWidgets('M40.6 Open URL twice opens one dialog', (tester) async {
    final rig = await _start(tester);
    await _press(tester, LogicalKeyboardKey.keyU, ctrl: true);
    await _press(tester, LogicalKeyboardKey.keyU, ctrl: true);
    await tester.pumpAndSettle();
    expect(find.byKey(_urlField), findsOneWidget);
    expect(find.byType(AlertDialog), findsOneWidget);

    await _press(tester, LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(_urlField), findsNothing);

    await _press(tester, LogicalKeyboardKey.keyU, ctrl: true);
    await tester.pumpAndSettle();
    expect(find.byKey(_urlField), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    await _press(tester, LogicalKeyboardKey.keyU, ctrl: true);
    await tester.pump();
    await rig.close();
    final afterFail = await _start(tester);
    await _press(tester, LogicalKeyboardKey.keyU, ctrl: true);
    await tester.pumpAndSettle();
    expect(find.byKey(_urlField), findsOneWidget);
    report.pass('M40.6');
    await afterFail.close();
  });
}
