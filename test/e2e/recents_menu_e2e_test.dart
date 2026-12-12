import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/l10n/app_localizations_en.dart';
import 'package:dacx/screens/player/widgets/player_center_panel.dart';
import 'package:dacx/screens/player/widgets/player_empty_state.dart';
import 'package:dacx/services/debug_log_service.dart';
import 'package:dacx/services/error_log_store.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/instance_mode_service.dart';
import 'package:dacx/services/settings_service.dart';
import 'package:dacx/widgets/transport_controls.dart';

import '../support/player_screen_harness.dart';
import '../support/recents_menu_report.dart';

final _l10n = AppLocalizationsEn();

final report = RecentsMenuReport(
  expectedIds: [
    for (var i = 1; i <= 2; i++) 'R1.$i',
    for (var i = 1; i <= 9; i++) 'R2.$i',
    for (var i = 1; i <= 4; i++) 'R3.$i',
  ],
);

const _historyKey = Key('recents-transport-button');
const _reopenItemKey = Key('reopen-last-menu-item');
const _clearItemKey = Key('clear-recents-menu-item');
const _openUrlKey = Key('open-url-transport-button');
const _compactKey = Key('transport-compact-overflow');

const _sameNameA = '/music/one/track.mp3';
const _sameNameB = '/music/two/track.mp3';

void _setWindow(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// The dock bar at the bottom of a window, where it sits in the app.
Future<void> _pumpBar(
  WidgetTester tester, {
  List<String> recents = const [],
  String? shortcut,
  List<String>? log,
  Size size = const Size(1000, 800),
  double textScale = 1,
}) async {
  _setWindow(tester, size);
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: TransportControls(
            isPlaying: false,
            volume: 50,
            hasMedia: false,
            speed: 1.0,
            loopMode: LoopMode.none,
            recentFiles: recents,
            onPlayPause: () {},
            onStop: () {},
            onOpenFile: () {},
            onOpenFolder: () {},
            onOpenUrl: () {},
            onReopenLast: () => log?.add('reopen'),
            onVolumeChanged: (_) {},
            onLoopModeChanged: (_) {},
            onRecentFileSelected: (path) => log?.add('recent:$path'),
            onClearRecentFiles: () => log?.add('clear'),
            onSettingsPressed: () {},
            reopenLastShortcut: shortcut,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _openBarMenu(WidgetTester tester, [Key key = _historyKey]) async {
  await tester.tap(find.byKey(key));
  await tester.pumpAndSettle();
}

Future<({SettingsService settings, HeadlessPlayerService player})> _pumpScreen(
  WidgetTester tester, {
  List<String> recents = const [],
  DebugLogService? debugLog,
}) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices(
    prefs: {if (recents.isNotEmpty) 'recent_files': jsonEncode(recents)},
  );
  final player = HeadlessPlayerService();
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: debugLog ?? services.debugLog,
      updates: services.updates,
      playerService: player,
      headlessMediaSurface: true,
    ),
  );
  await _settle(tester);
  return (settings: services.settings, player: player);
}

/// Fixed pumps: the player screen has animations that never settle.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _tapAndSettle(WidgetTester tester, Key key) async {
  await tester.tap(find.byKey(key));
  await _settle(tester);
}

bool _historyEnabled(WidgetTester tester) =>
    tester
        .widget<IconButton>(
          find.descendant(
            of: find.byKey(_historyKey),
            matching: find.byType(IconButton),
          ),
        )
        .onPressed !=
    null;

Directory _tempDir() {
  final dir = Directory.systemTemp.createTempSync('dacx_recents_menu_');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  return dir;
}

List<String> _makeFiles(Directory dir, int count) => [
  for (var i = 0; i < count; i++)
    (File(p.join(dir.path, 'track$i.mp3'))..writeAsBytesSync([0])).path,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(PlayerScreenHarness.installChannelMocks);
  tearDown(PlayerScreenHarness.uninstallChannelMocks);
  tearDownAll(report.write);

  group('R1 welcome card', () {
    testWidgets('R1.1 the card names no recent file', (tester) async {
      final files = _makeFiles(_tempDir(), 5);
      final screen = await _pumpScreen(tester, recents: files);
      expect(screen.settings.recentFiles, files);

      final card = find.byType(PlayerEmptyState);
      expect(card, findsOneWidget);
      final texts = tester
          .widgetList<Text>(
            find.descendant(of: card, matching: find.byType(Text)),
          )
          .map((text) => text.data ?? '')
          .toList();
      expect(texts, isNotEmpty);
      for (final file in files) {
        expect(texts, everyElement(isNot(contains(p.basename(file)))));
        expect(find.byTooltip(file), findsNothing);
      }
      expect(texts, isNot(contains('Recent')));
      expect(texts, isNot(contains('Reopen Last')));
      report.pass('R1.1');
    });

    testWidgets('R1.2 the card is the same with and without recents', (
      tester,
    ) async {
      Future<(Rect, double)> measure(List<String> recents) async {
        await _pumpScreen(tester, recents: recents);
        final hero = find.byType(PlayerCenterIconSurface);
        return (
          tester.getRect(find.byType(PlayerCenterPanel)),
          tester.widget<PlayerCenterIconSurface>(hero).diameter,
        );
      }

      final without = await measure(const []);
      final with5 = await measure(_makeFiles(_tempDir(), 5));
      expect(with5, without);
      expect(with5.$2, 132);
      report.pass('R1.2');
    });
  });

  group('R2 history menu', () {
    testWidgets('R2.1 the dock has one history control', (tester) async {
      await _pumpBar(tester, recents: const [_sameNameA]);
      expect(find.byKey(_historyKey), findsOneWidget);
      expect(find.byIcon(Icons.history), findsOneWidget);
      expect(find.byIcon(Icons.arrow_drop_down), findsNothing);
      expect(
        find.byKey(const Key('reopen-last-transport-button')),
        findsNothing,
      );
      report.pass('R2.1');
    });

    testWidgets('R2.2 with no recents it is disabled and stays in place', (
      tester,
    ) async {
      await _pumpBar(tester, recents: const [_sameNameA]);
      final filled = tester.getRect(find.byKey(_historyKey));
      expect(_historyEnabled(tester), isTrue);

      for (final recents in const [
        <String>[],
        ['', '  '],
      ]) {
        await _pumpBar(tester, recents: recents);
        expect(tester.getRect(find.byKey(_historyKey)), filled);
        expect(_historyEnabled(tester), isFalse, reason: '$recents');
        await tester.tap(find.byKey(_historyKey), warnIfMissed: false);
        await tester.pumpAndSettle();
        expect(find.byKey(_reopenItemKey), findsNothing);
      }
      report.pass('R2.2');
    });

    testWidgets('R2.3 reopen first, then recents in order, then clear', (
      tester,
    ) async {
      const recents = [_sameNameA, '/videos/clip.mkv', _sameNameB];
      await _pumpBar(tester, recents: recents);
      await _openBarMenu(tester);
      final tops = [
        tester.getTopLeft(find.byKey(_reopenItemKey)).dy,
        for (final path in recents)
          tester.getTopLeft(find.byKey(ValueKey<String>(path))).dy,
        tester.getTopLeft(find.byKey(_clearItemKey)).dy,
      ];
      for (var i = 1; i < tops.length; i++) {
        expect(tops[i], greaterThan(tops[i - 1]), reason: 'item $i');
      }
      expect(find.byType(PopupMenuDivider), findsNWidgets(2));
      report.pass('R2.3');
    });

    testWidgets('R2.4 reopen shows its shortcut only when bound', (
      tester,
    ) async {
      List<String?> labels() => [
        for (final text in tester.widgetList<Text>(
          find.descendant(
            of: find.byKey(_reopenItemKey),
            matching: find.byType(Text),
          ),
        ))
          text.data,
      ];

      await _pumpBar(tester, recents: const [_sameNameA], shortcut: 'Ctrl+L');
      await _openBarMenu(tester);
      expect(labels(), [_l10n.tooltipReopenLast, 'Ctrl+L']);

      for (final unbound in [null, '']) {
        await _pumpBar(tester, recents: const [_sameNameA], shortcut: unbound);
        await _openBarMenu(tester);
        expect(labels(), [_l10n.tooltipReopenLast]);
      }
      report.pass('R2.4');
    });

    testWidgets('R2.5 each item fires its own callback once', (tester) async {
      final log = <String>[];
      await _pumpBar(tester, recents: const [_sameNameA, _sameNameB], log: log);
      final expected = <Key, String>{
        _reopenItemKey: 'reopen',
        const ValueKey<String>(_sameNameB): 'recent:$_sameNameB',
        _clearItemKey: 'clear',
      };
      for (final entry in expected.entries) {
        log.clear();
        await _openBarMenu(tester);
        await tester.tap(find.byKey(entry.key));
        await tester.pumpAndSettle();
        expect(log, [entry.value]);
      }
      report.pass('R2.5');
    });

    testWidgets('R2.6 rows with the same name have full-path tooltips', (
      tester,
    ) async {
      await _pumpBar(tester, recents: const [_sameNameA, _sameNameB]);
      await _openBarMenu(tester);
      expect(find.text('track.mp3'), findsNWidgets(2));
      expect(find.byTooltip(_sameNameA), findsOneWidget);
      expect(find.byTooltip(_sameNameB), findsOneWidget);
      report.pass('R2.6');
    });

    testWidgets('R2.7 the narrow menu clears recents when there are any', (
      tester,
    ) async {
      final log = <String>[];
      const narrow = Size(600, 800);
      await _pumpBar(tester, size: narrow, log: log);
      await _openBarMenu(tester, _compactKey);
      expect(find.byKey(_clearItemKey), findsNothing);

      await _pumpBar(
        tester,
        recents: const [_sameNameA],
        size: narrow,
        log: log,
      );
      await _openBarMenu(tester, _compactKey);
      await tester.ensureVisible(find.byKey(_clearItemKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_clearItemKey));
      await tester.pumpAndSettle();
      expect(log, ['clear']);
      report.pass('R2.7');
    });

    testWidgets('R2.8 large text and short windows never overflow', (
      tester,
    ) async {
      final recents = [
        for (var i = 0; i < 10; i++) '/music/${'long' * 30}$i.mp3',
      ];
      for (final size in const [Size(1000, 800), Size(1000, 300)]) {
        for (final scale in const [1.0, 2.0]) {
          final log = <String>[];
          await _pumpBar(
            tester,
            recents: recents,
            shortcut: 'Ctrl+Shift+L',
            size: size,
            textScale: scale,
            log: log,
          );
          await _openBarMenu(tester);
          expect(tester.takeException(), isNull, reason: '$size x$scale');

          // The last item is reachable by scrolling.
          await tester.ensureVisible(find.byKey(_clearItemKey));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(_clearItemKey));
          await tester.pumpAndSettle();
          expect(log, ['clear'], reason: '$size x$scale');
        }
      }
      report.pass('R2.8');
    });

    testWidgets('R2.9 the icon colour matches the button beside it', (
      tester,
    ) async {
      Color? iconColor(Key key) => IconTheme.of(
        tester.element(
          find.descendant(of: find.byKey(key), matching: find.byType(Icon)),
        ),
      ).color;

      await _pumpBar(tester, recents: const [_sameNameA]);
      expect(iconColor(_openUrlKey), isNotNull);
      expect(iconColor(_historyKey), iconColor(_openUrlKey));
      report.pass('R2.9');
    });
  });

  group('R3 wiring', () {
    testWidgets('R3.1 reopen opens the newest, a row opens its own file', (
      tester,
    ) async {
      final files = _makeFiles(_tempDir(), 3);
      final reopen = await _pumpScreen(tester, recents: files);
      await _tapAndSettle(tester, _historyKey);
      await _tapAndSettle(tester, _reopenItemKey);
      expect(reopen.player.openCalls.map((call) => p.basename(call.path)), [
        'track0.mp3',
      ]);

      final pick = await _pumpScreen(tester, recents: files);
      await _tapAndSettle(tester, _historyKey);
      await _tapAndSettle(tester, ValueKey<String>(files[2]));
      expect(pick.player.openCalls.map((call) => p.basename(call.path)), [
        'track2.mp3',
      ]);
      expect(pick.settings.recentFiles.first, endsWith('track2.mp3'));
      report.pass('R3.1');
    });

    testWidgets('R3.2 clear empties settings and disables the button', (
      tester,
    ) async {
      final screen = await _pumpScreen(
        tester,
        recents: _makeFiles(_tempDir(), 2),
      );
      expect(_historyEnabled(tester), isTrue);
      await _tapAndSettle(tester, _historyKey);
      await _tapAndSettle(tester, _clearItemKey);
      expect(screen.settings.recentFiles, isEmpty);
      expect(_historyEnabled(tester), isFalse);
      report.pass('R3.2');
    });

    testWidgets('R3.3 clear deletes stored errors from the dock and menu bar', (
      tester,
    ) async {
      final dir = _tempDir();
      final errors = File(p.join(dir.path, ErrorLogStore.fileName));
      final files = _makeFiles(dir, 1);

      Future<void> check(Future<void> Function() clear) async {
        errors.writeAsStringSync('2026-01-01 could not open ${files.first}\n');
        final debugLog = DebugLogService(
          isEnabled: () => false,
          errorStore: ErrorLogStore(errors.path),
        );
        final screen = await _pumpScreen(
          tester,
          recents: files,
          debugLog: debugLog,
        );
        expect(errors.existsSync(), isTrue);
        await clear();
        expect(screen.settings.recentFiles, isEmpty);
        expect(errors.existsSync(), isFalse);
      }

      await check(() async {
        await _tapAndSettle(tester, _historyKey);
        await _tapAndSettle(tester, _clearItemKey);
      });

      // File > Open Recent > Clear Menu exists only on macOS.
      if (Platform.isMacOS) {
        await check(() async {
          const channel = PlayerScreenHarness.windowMethodsChannel;
          await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
            channel.name,
            channel.codec.encodeMethodCall(
              const MethodCall(InstanceModeService.clearRecentFilesMethod),
            ),
            (_) {},
          );
          await _settle(tester);
        });
      }
      report.pass('R3.3');
    });

    testWidgets('R3.4 shortcuts still work after the menu closes', (
      tester,
    ) async {
      Future<void> expectShortcutsWork(String reason) async {
        final before = PlayerScreenHarness.fullscreenCalls.length;
        await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
        await _settle(tester);
        expect(
          PlayerScreenHarness.fullscreenCalls.length,
          before + 1,
          reason: reason,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
        await _settle(tester);
      }

      await _pumpScreen(tester, recents: _makeFiles(_tempDir(), 2));
      await _tapAndSettle(tester, _historyKey);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(find.byKey(_reopenItemKey), findsNothing);
      await expectShortcutsWork('after Escape');

      await _tapAndSettle(tester, _historyKey);
      await _tapAndSettle(tester, _clearItemKey);
      expect(_historyEnabled(tester), isFalse);
      await expectShortcutsWork('after Clear');
      report.pass('R3.4');
    });
  });
}
