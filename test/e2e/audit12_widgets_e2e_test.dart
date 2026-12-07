import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/l10n/app_localizations_en.dart';
import 'package:dacx/models/chapter_info.dart';
import 'package:dacx/playback/osd_policy.dart';
import 'package:dacx/playback/player_controller.dart';
import 'package:dacx/playback/sleep_timer_controller.dart';
import 'package:dacx/screens/player/widgets/media_surface.dart';
import 'package:dacx/screens/player/widgets/player_bottom_dock.dart';
import 'package:dacx/screens/player/widgets/player_empty_state.dart';
import 'package:dacx/screens/player/widgets/player_more_menu.dart';
import 'package:dacx/services/advanced_playback_controller.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/player_shortcuts_service.dart';
import 'package:dacx/services/playlist_service.dart';
import 'package:dacx/services/seek_preview_service.dart';
import 'package:dacx/services/settings_service.dart';
import 'package:dacx/theme/window_visuals.dart';
import 'package:dacx/widgets/compact_exit_button.dart';
import 'package:dacx/widgets/equalizer_dialog.dart';
import 'package:dacx/widgets/open_url_dialog.dart';
import 'package:dacx/widgets/osd_overlay.dart';
import 'package:dacx/widgets/transport_controls.dart';

import '../support/audit12_report.dart';

final report = Audit12Report(
  'widgets',
  expectedIds: [for (var i = 1; i <= 9; i++) 'M11.$i'],
);

final _l10n = AppLocalizationsEn();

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

Widget _app(Widget body, {double textScale = 1.0}) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: _theme(),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context)
        .copyWith(textScaler: TextScaler.linear(textScale)),
    child: child!,
  ),
  home: Scaffold(body: body),
);

void _setWindow(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Rect _viewRect(Size size) => Offset.zero & size;

bool _insideView(Rect rect, Size size) {
  return _viewRect(size).contains(rect.topLeft) &&
      _viewRect(size).contains(rect.bottomRight);
}

// OSD: a transient message is shown when its opacity target is 1.0.
Widget _osd({required String message, String? token, Duration? position}) {
  return _app(
    SizedBox(
      width: 600,
      height: 400,
      child: Stack(
        children: [
          OsdOverlay(
            title: 'Track',
            position: position ?? Duration.zero,
            duration: const Duration(minutes: 1),
            visible: true,
            transientMessage: message,
            transientToken: token,
            autoHide: const Duration(milliseconds: 200),
          ),
        ],
      ),
    ),
  );
}

double _transientOpacity(WidgetTester tester, String text) {
  return tester
      .widget<AnimatedOpacity>(
        find
            .ancestor(
              of: find.text(text),
              matching: find.byType(AnimatedOpacity),
            )
            .first,
      )
      .opacity;
}

Future<SettingsService> _settings({
  Map<String, Object> prefs = const {},
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  final sp = await SharedPreferences.getInstance();
  final settings = SettingsService(sp);
  addTearDown(settings.dispose);
  return settings;
}

Widget _surface(
  PlayerController player,
  SettingsService settings, {
  bool hasMedia = true,
}) {
  return _app(
    MediaSurface(
      player: player,
      settings: settings,
      hasMedia: hasMedia,
      videoController: null,
      mediaDisplayTitle: null,
      mediaDisplayArtist: null,
      mediaDisplayAlbum: null,
      recentFiles: const [],
      onOpenRecent: (_) {},
      compactMode: false,
      isFullscreen: false,
      fullscreenChromeVisible: true,
      onTap: () {},
      onDoubleTap: () {},
      onHover: () {},
      onScrollVolume: (_, _) {},
      onDismissEmptyStateTip: () {},
      onOpenFile: () {},
      onOpenFolder: () {},
      onOpenPlaylist: () {},
      onOpenUrl: () {},
      onReopenLast: () {},
    ),
  );
}

// Equalizer: opens the dialog from a host button.
Future<SettingsService> _pumpEqualizer(
  WidgetTester tester,
  Size size, {
  double textScale = 1.0,
  List<double>? bands,
}) async {
  _setWindow(tester, size);
  final settings = await _settings(
    prefs: {if (bands != null) 'eq_bands': jsonEncode(bands)},
  );
  await tester.pumpWidget(
    _app(
      Builder(
        builder: (context) => TextButton(
          onPressed: () => showEqualizerDialog(
            context: context,
            settings: settings,
            onApply: () async {},
          ),
          child: const Text('open'),
        ),
      ),
      textScale: textScale,
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return settings;
}

// Empty state: the tip, Dismiss and the recent rows.
Widget _empty({
  List<String> recents = const [],
  String? reopenLastShortcut,
  bool tipDismissed = false,
}) {
  return PlayerEmptyState(
    tipDismissed: tipDismissed,
    onDismissTip: () {},
    onOpenFile: () {},
    onOpenFolder: () {},
    onOpenPlaylist: () {},
    onOpenUrl: () {},
    onReopenLast: () {},
    recentFiles: recents,
    onOpenRecent: (_) {},
    reopenLastShortcut: reopenLastShortcut,
  );
}

final _fiveRecents = [for (var i = 0; i < 5; i++) '/music/album/track-$i.mp3'];

// Transport bar: full layout at 1000 px, compact layout below 848 px.
Widget _transport({
  String? reopenLastShortcut,
  String? openUrlShortcut,
  double speed = 1.0,
  double width = 1000,
}) {
  return _app(
    SizedBox(
      width: width,
      child: TransportControls(
        isPlaying: false,
        volume: 50,
        hasMedia: true,
        speed: speed,
        loopMode: LoopMode.none,
        recentFiles: const [],
        onPlayPause: () {},
        onStop: () {},
        onOpenFile: () {},
        onOpenUrl: () {},
        onReopenLast: () {},
        reopenLastShortcut: reopenLastShortcut,
        openUrlShortcut: openUrlShortcut,
        onVolumeChanged: (_) {},
        onLoopModeChanged: (_) {},
        onRecentFileSelected: (_) {},
        onSettingsPressed: () {},
        onPrevious: () {},
        onNext: () {},
        onCycleSpeed: () {},
      ),
    ),
  );
}

// Bottom dock with the real settings, so hints come from the keybinds.
Future<void> _pumpDock(WidgetTester tester, SettingsService settings) async {
  _setWindow(tester, const Size(1200, 300));
  final sleep = SleepTimerController();
  final advanced = AdvancedPlaybackController(
    settings: settings,
    player: HeadlessPlayerService(),
  );
  addTearDown(() {
    advanced.dispose();
    sleep.dispose();
  });
  final player = PlayerController()
    ..position = const Duration(seconds: 33)
    ..duration = const Duration(minutes: 1)
    ..chapters = const <ChapterInfo>[];
  await tester.pumpWidget(
    _app(
      PlayerBottomDock(
        sleepTimer: sleep,
        advancedPlayback: advanced,
        player: player,
        settings: settings,
        seekPreviewService: SeekPreviewService(),
        hasMedia: true,
        onSeekStart: () {},
        onSeekChange: (_) {},
        onSeekEnd: (_) {},
        onPlayPause: () {},
        onStop: () {},
        onOpenFile: () {},
        onOpenFolder: () {},
        onOpenUrl: () {},
        onReopenLast: () {},
        onVolumeChanged: (_) {},
        onLoopModeChanged: (_) {},
        onRecentFileSelected: (_) {},
        onSettingsPressed: () {},
        onMoreActions: (_) {},
        onPrevious: () {},
        onNext: () {},
        onToggleQueue: () {},
        onToggleMute: () {},
        onCycleSpeed: () {},
      ),
    ),
  );
  await tester.pump();
}

// More menu: the real overlay menu at its standard 280 px width.
Future<void> _openMoreMenu(WidgetTester tester) async {
  _setWindow(tester, const Size(1600, 1000));
  final settings = await _settings();
  final sleep = SleepTimerController();
  addTearDown(sleep.dispose);
  late BuildContext hostContext;
  await tester.pumpWidget(
    _app(
      Builder(
        builder: (context) {
          hostContext = context;
          return const SizedBox.expand();
        },
      ),
    ),
  );
  unawaited(
    showPlayerMoreMenu(
      context: hostContext,
      hasAudioOptions: false,
      hasSubOptions: false,
      hasChapters: ValueNotifier<bool>(false),
      hasCurrentFile: () => true,
      compactMode: () => false,
      settings: settings,
      sleepTimer: sleep,
      playlist: PlaylistService(),
      onSetShuffle: (_) {},
    ),
  );
  await tester.pump();
  await tester.pump();
  await tester.pumpAndSettle();
}

// Open URL: a host button opens the dialog.
Future<void> _pumpOpenUrl(WidgetTester tester, Size size) async {
  _setWindow(tester, size);
  await tester.pumpWidget(
    _app(
      Builder(
        builder: (context) => TextButton(
          onPressed: () => OpenUrlDialog.show(context),
          child: const Text('open'),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

bool _focusInside(WidgetTester tester, Finder finder) {
  final target = tester.element(finder);
  final focused = FocusManager.instance.primaryFocus?.context;
  var inside = false;
  focused?.visitAncestorElements((element) {
    inside = element == target;
    return !inside;
  });
  return inside;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDownAll(report.write);

  group('M11.1 and M11.2 OSD re-arms on a new token', () {
    testWidgets('M11.1 a repeated message with a new token shows again', (
      tester,
    ) async {
      await tester.pumpWidget(_osd(message: 'Volume 50%', token: 't1'));
      await tester.pump();
      expect(_transientOpacity(tester, 'Volume 50%'), 1.0);
      await tester.pump(const Duration(milliseconds: 400));
      expect(_transientOpacity(tester, 'Volume 50%'), 0.0);

      await tester.pumpWidget(_osd(message: 'Volume 50%', token: 't2'));
      await tester.pump();
      expect(_transientOpacity(tester, 'Volume 50%'), 1.0);
      report.pass('M11.1');
    });

    testWidgets('M11.2 a rebuild with the same token does not re-show', (
      tester,
    ) async {
      await tester.pumpWidget(_osd(message: 'Volume 50%', token: 't1'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(_transientOpacity(tester, 'Volume 50%'), 0.0);

      await tester.pumpWidget(
        _osd(
          message: 'Volume 50%',
          token: 't1',
          position: const Duration(seconds: 5),
        ),
      );
      await tester.pump();
      expect(_transientOpacity(tester, 'Volume 50%'), 0.0);
      report.pass('M11.2');
    });

    testWidgets('M11.1 MediaSurface passes the raw timestamped token', (
      tester,
    ) async {
      _setWindow(tester, const Size(800, 500));
      final settings = await _settings();
      final player = PlayerController();
      player.osdTransientMessage = OsdPolicy.formatTransientMessage(
        'Volume 50%',
        timestampMs: 1000,
      );
      await tester.pumpWidget(_surface(player, settings));
      await tester.pump(const Duration(seconds: 3));
      expect(_transientOpacity(tester, 'Volume 50%'), 0.0);

      player.osdTransientMessage = OsdPolicy.formatTransientMessage(
        'Volume 50%',
        timestampMs: 2000,
      );
      await tester.pumpWidget(_surface(player, settings));
      await tester.pump();
      expect(_transientOpacity(tester, 'Volume 50%'), 1.0);
      expect(tester.takeException(), isNull);
    });
  });

  group('M11.3 equalizer fits small windows', () {
    for (final c in const [
      (size: Size(480, 320), scale: 1.0),
      (size: Size(900, 320), scale: 1.0),
      (size: Size(900, 320), scale: 2.0),
      (size: Size(480, 320), scale: 2.0),
    ]) {
      testWidgets('M11.3 no overflow at ${c.size.width.toInt()}x'
          '${c.size.height.toInt()} scale ${c.scale}', (tester) async {
        await _pumpEqualizer(
          tester,
          c.size,
          textScale: c.scale,
          bands: [3, 0, 0, 0, 0, 0, 0, 0, 0, 0],
        );
        expect(tester.takeException(), isNull);
        expect(find.text(_l10n.eqGainDb('3')), findsOneWidget);
        final reset = find.widgetWithText(TextButton, _l10n.actionReset);
        final close = find.widgetWithText(TextButton, _l10n.actionClose);
        expect(_insideView(tester.getRect(reset), c.size), isTrue);
        expect(_insideView(tester.getRect(close), c.size), isTrue);
        report.pass('M11.3');
      });
    }

    testWidgets('M11.3 Reset and Close are tappable at 480x320', (
      tester,
    ) async {
      final settings = await _pumpEqualizer(
        tester,
        const Size(480, 320),
        bands: [3, 0, 0, 0, 0, 0, 0, 0, 0, 0],
      );
      await tester.tap(find.widgetWithText(TextButton, _l10n.actionReset));
      await tester.pumpAndSettle();
      expect(settings.eqBands.every((g) => g == 0), isTrue);

      await tester.tap(find.widgetWithText(TextButton, _l10n.actionClose));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('M11.3 insetPadding is 12 vertical under 420 px high', (
      tester,
    ) async {
      await _pumpEqualizer(tester, const Size(900, 320));
      final short = tester
          .widget<AlertDialog>(find.byType(AlertDialog))
          .insetPadding;
      expect(short?.top, 12);
      await tester.tap(find.widgetWithText(TextButton, _l10n.actionClose));
      await tester.pumpAndSettle();

      await _pumpEqualizer(tester, const Size(900, 800));
      final tall = tester
          .widget<AlertDialog>(find.byType(AlertDialog))
          .insetPadding;
      expect(tall?.top, 24);
      report.pass('M11.3');
    });
  });

  group('M11.4 empty state fits 960x600', () {
    testWidgets('M11.4 five recents at 960x600 keep Dismiss in view', (
      tester,
    ) async {
      const size = Size(960, 600);
      _setWindow(tester, size);
      await tester.pumpWidget(_app(_empty(recents: _fiveRecents)));
      await tester.pumpAndSettle();
      for (var i = 0; i < 5; i++) {
        expect(find.byKey(Key('empty-recent-$i')), findsOneWidget);
      }
      final dismiss = find.byKey(const Key('empty-state-tip-dismiss'));
      expect(_insideView(tester.getRect(dismiss), size), isTrue);
      final tip = find.text(_l10n.emptyStateTipReopenLastNoShortcut);
      expect(
        tester.getCenter(tip).dy,
        closeTo(tester.getCenter(dismiss).dy, 1),
        reason: 'tip and Dismiss share one row',
      );
      final scrollbar = tester.widget<Scrollbar>(find.byType(Scrollbar));
      expect(scrollbar.thumbVisibility, isTrue);
      expect(tester.takeException(), isNull);
      report.pass('M11.4');
    });

    testWidgets('M11.4 compact layout shows at most three rows', (
      tester,
    ) async {
      _setWindow(tester, const Size(960, 500));
      await tester.pumpWidget(_app(_empty(recents: _fiveRecents)));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('empty-recent-2')), findsOneWidget);
      expect(find.byKey(const Key('empty-recent-3')), findsNothing);
      report.pass('M11.4');
    });
  });

  group('M11.5 tooltips use the active shortcut', () {
    testWidgets('M11.5 hint text is added to both Reopen Last and Open URL', (
      tester,
    ) async {
      _setWindow(tester, const Size(1000, 200));
      await tester.pumpWidget(
        _transport(reopenLastShortcut: 'Ctrl+R', openUrlShortcut: 'Ctrl+U'),
      );
      await tester.pump();
      final reopen = tester.widget<IconButton>(
        find.byKey(const Key('reopen-last-transport-button')),
      );
      expect(
        reopen.tooltip,
        _l10n.tooltipWithShortcut(_l10n.tooltipReopenLast, 'Ctrl+R'),
      );
      final openUrl = tester.widget<IconButton>(
        find.byKey(const Key('open-url-transport-button')),
      );
      expect(
        openUrl.tooltip,
        _l10n.tooltipWithShortcut(_l10n.tooltipOpenUrl, 'Ctrl+U'),
      );
      report.pass('M11.5');
    });

    testWidgets('M11.5 a missing hint shows the plain label', (tester) async {
      _setWindow(tester, const Size(1000, 200));
      await tester.pumpWidget(_transport());
      await tester.pump();
      final reopen = tester.widget<IconButton>(
        find.byKey(const Key('reopen-last-transport-button')),
      );
      expect(reopen.tooltip, _l10n.tooltipReopenLast);
      final openUrl = tester.widget<IconButton>(
        find.byKey(const Key('open-url-transport-button')),
      );
      expect(openUrl.tooltip, _l10n.tooltipOpenUrl);
      report.pass('M11.5');
    });

    testWidgets('M11.5 compact overflow entries carry the hint in a tooltip', (
      tester,
    ) async {
      _setWindow(tester, const Size(600, 200));
      await tester.pumpWidget(
        _transport(
          reopenLastShortcut: 'Ctrl+R',
          openUrlShortcut: 'Ctrl+U',
          width: 600,
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('transport-compact-overflow')));
      await tester.pumpAndSettle();
      String messageFor(String label) => tester
          .widget<Tooltip>(
            find
                .ancestor(of: find.text(label), matching: find.byType(Tooltip))
                .first,
          )
          .message!;
      expect(
        messageFor(_l10n.tooltipReopenLast),
        _l10n.tooltipWithShortcut(_l10n.tooltipReopenLast, 'Ctrl+R'),
      );
      await tester.scrollUntilVisible(find.text(_l10n.tooltipOpenUrl), 40);
      expect(
        messageFor(_l10n.tooltipOpenUrl),
        _l10n.tooltipWithShortcut(_l10n.tooltipOpenUrl, 'Ctrl+U'),
      );
      report.pass('M11.5');
    });

    testWidgets('M11.5 the dock follows a custom binding and skips unbound', (
      tester,
    ) async {
      final settings = await _settings();
      settings.keybinds = {
        ...settings.keybinds,
        PlayerShortcutAction.reopenLast.name: ['Ctrl+Shift+L'],
      };
      await _pumpDock(tester, settings);
      final hint = PlayerShortcutsService.displayHint(
        settings,
        PlayerShortcutAction.reopenLast,
      );
      expect(hint, isNotNull);
      final reopen = tester.widget<IconButton>(
        find.byKey(const Key('reopen-last-transport-button')),
      );
      expect(
        reopen.tooltip,
        _l10n.tooltipWithShortcut(_l10n.tooltipReopenLast, hint!),
      );

      settings.keybinds = {
        ...settings.keybinds,
        PlayerShortcutAction.reopenLast.name: <String>[],
      };
      await tester.pumpWidget(Container());
      await _pumpDock(tester, settings);
      final unbound = tester.widget<IconButton>(
        find.byKey(const Key('reopen-last-transport-button')),
      );
      expect(unbound.tooltip, _l10n.tooltipReopenLast);
      report.pass('M11.5');
    });

    testWidgets('M11.5 the empty-state tip uses the shortcut when given', (
      tester,
    ) async {
      _setWindow(tester, const Size(960, 600));
      await tester.pumpWidget(
        _app(_empty(recents: _fiveRecents, reopenLastShortcut: 'Ctrl+R')),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(_l10n.emptyStateTipReopenLastWithShortcut('Ctrl+R')),
        findsOneWidget,
      );
      report.pass('M11.5');
    });

    testWidgets('M11.5 unbound Reopen Last tip names no shortcut', (
      tester,
    ) async {
      _setWindow(tester, const Size(960, 600));
      await tester.pumpWidget(_app(_empty(recents: _fiveRecents)));
      await tester.pumpAndSettle();
      final texts = tester
          .widgetList<Text>(
            find.descendant(
              of: find.byType(PlayerEmptyState),
              matching: find.byType(Text),
            ),
          )
          .map((t) => t.data ?? '');
      expect(texts, everyElement(isNot(contains('Ctrl/Cmd'))));
      expect(
        find.text(_l10n.emptyStateTipReopenLastNoShortcut),
        findsOneWidget,
      );

      final settings = await _settings();
      settings.keybinds = {
        ...settings.keybinds,
        PlayerShortcutAction.reopenLast.name: <String>[],
      };
      expect(
        PlayerShortcutsService.displayHint(
          settings,
          PlayerShortcutAction.reopenLast,
        ),
        isNull,
      );
      await tester.pumpWidget(
        _surface(PlayerController(), settings, hasMedia: false),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(_l10n.emptyStateTipReopenLastNoShortcut),
        findsOneWidget,
      );
      report.pass('M11.5');
    });

    testWidgets('M11.5 MediaSurface feeds the tip from the active binding', (
      tester,
    ) async {
      _setWindow(tester, const Size(960, 600));
      final settings = await _settings();
      settings.keybinds = {
        ...settings.keybinds,
        PlayerShortcutAction.reopenLast.name: ['Ctrl+Shift+L'],
      };
      await tester.pumpWidget(
        _surface(PlayerController(), settings, hasMedia: false),
      );
      await tester.pumpAndSettle();
      final hint = PlayerShortcutsService.displayHint(
        settings,
        PlayerShortcutAction.reopenLast,
      );
      expect(hint, isNotNull);
      expect(
        find.text(_l10n.emptyStateTipReopenLastWithShortcut(hint!)),
        findsOneWidget,
      );
      report.pass('M11.5');
    });
  });

  group('M11.6 menu label', () {
    testWidgets('M11.6 Mini-player is not ellipsised at 280 px', (
      tester,
    ) async {
      await _openMoreMenu(tester);
      final label = find.text(_l10n.menuMiniPlayer);
      expect(label, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(label);
      expect(paragraph.didExceedMaxLines, isFalse);
      expect(tester.takeException(), isNull);
      report.pass('M11.6');
    });
  });

  group('M11.7 Open URL field', () {
    testWidgets('M11.7 the field is at least 400 px in a 1000 px window', (
      tester,
    ) async {
      await _pumpOpenUrl(tester, const Size(1000, 700));
      final field = find.byKey(const Key('open-url-text-field'));
      expect(tester.getSize(field).width, greaterThanOrEqualTo(400));
      report.pass('M11.7');
    });

    testWidgets('M11.7 no overflow in a 480 px window', (tester) async {
      await _pumpOpenUrl(tester, const Size(480, 600));
      expect(tester.takeException(), isNull);
      report.pass('M11.7');
    });
  });

  group('M11.8 speed chip', () {
    testWidgets('M11.8 Previous does not move when the speed label changes', (
      tester,
    ) async {
      _setWindow(tester, const Size(1000, 200));
      final previous = find.widgetWithIcon(IconButton, Icons.skip_previous);
      await tester.pumpWidget(_transport());
      await tester.pumpAndSettle();
      final before = tester.getRect(previous);

      await tester.pumpWidget(_transport(speed: 1.25));
      await tester.pumpAndSettle();
      expect(find.text('1.25×'), findsOneWidget);
      expect(tester.getRect(previous), before);
      report.pass('M11.8');
    });

    testWidgets('M11.8 the speed chip is at least 24 px high', (tester) async {
      _setWindow(tester, const Size(1000, 200));
      await tester.pumpWidget(_transport());
      await tester.pumpAndSettle();
      final chip = find.byKey(const Key('transport-speed-chip'));
      expect(tester.getSize(chip).height, greaterThanOrEqualTo(24));
      report.pass('M11.8');
    });
  });

  group('M11.9 mini-player exit button', () {
    testWidgets('M11.9 Tab reaches it and Enter or Space activates it', (
      tester,
    ) async {
      _setWindow(tester, const Size(300, 200));
      var presses = 0;
      await tester.pumpWidget(
        _app(Center(child: CompactExitButton(onPressed: () => presses++))),
      );
      await tester.pump();
      final button = find.byType(CompactExitButton);
      BoxDecoration look() =>
          tester
                  .widget<AnimatedContainer>(find.byType(AnimatedContainer))
                  .decoration
              as BoxDecoration;
      expect(tester.getSize(button), const Size(28, 28));
      expect(look().color, Colors.black.withValues(alpha: 0.48));
      expect(look().border!.top.width, 1);

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(_focusInside(tester, button), isTrue);
      expect(look().color, Colors.black.withValues(alpha: 0.48));

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(presses, 1);

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(presses, 2);
      expect(tester.takeException(), isNull);
      report.pass('M11.9');
    });
  });
}
