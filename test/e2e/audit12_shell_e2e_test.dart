import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/models/playable_source.dart';
import 'package:dacx/playback/player_controller.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/media_session_service.dart';
import 'package:dacx/theme/window_visuals.dart';
import 'package:dacx/widgets/compact_exit_button.dart';
import 'package:dacx/widgets/custom_title_bar.dart';

import '../support/audit12_report.dart';
import '../support/player_screen_harness.dart';

const _screen = Size(1600, 1000);
const _preSize = Size(1200, 800);
const _prePosition = Offset(40, 60);
const _transition = Duration(milliseconds: 40);
const _suffix = ' - Dacx';

final report = Audit12Report(
  'shell',
  expectedIds: [for (var i = 1; i <= 8; i++) 'M10.$i'],
);

late Directory _tempDir;

String _touch(String name) {
  final file = File(p.join(_tempDir.path, name));
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(const []);
  return file.path;
}

Future<void> _settle(WidgetTester tester, {int steps = 10}) async {
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Fullscreen chrome hides after a 3 s idle timer; flush it so no timer leaks.
Future<void> _flushChromeTimer(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 4));
}

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await _settle(tester, steps: 2);
}

Future<void> _toggleMini(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
  await _settle(tester);
}

Future<void> _emitWindowEvent(String eventName) async {
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        'window_manager',
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('onEvent', {'eventName': eventName}),
        ),
        (_) {},
      );
}

bool _isMenuItem(Widget w) => w is MenuItemButton || w is SubmenuButton;

/// Window manager that moves the window size to the screen size on enter and
/// restores it only after a short transition, as the real plugin does.
final class _Window {
  Size size = _preSize;
  Offset position = _prePosition;
  bool fullscreen = false;
  bool maximized = false;
  final List<MethodCall> calls = <MethodCall>[];
  ({Size size, Offset position})? _beforeFullscreen;

  List<MethodCall> of(String method) => [
    for (final call in calls)
      if (call.method == method) call,
  ];

  List<String> get titles => [
    for (final call in of('setTitle'))
      (call.arguments as Map<Object?, Object?>)['title']! as String,
  ];

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PlayerScreenHarness.windowManagerChannel, (
          call,
        ) async {
          calls.add(call);
          return _handle(call);
        });
  }

  Future<Object?> _handle(MethodCall call) async {
    switch (call.method) {
      case 'isFullScreen':
        return fullscreen;
      case 'isMaximized':
        // A fullscreen window is not reported as maximized.
        return maximized && !fullscreen;
      case 'isMinimized':
        return false;
      case 'maximize':
        maximized = true;
        return null;
      case 'unmaximize':
        maximized = false;
        return null;
      case 'setFullScreen':
        final args = call.arguments;
        final enabled = args is bool
            ? args
            : (args as Map<Object?, Object?>)['isFullScreen'] as bool? ?? false;
        _setFullscreen(enabled);
        return null;
      case 'getBounds':
        return {
          'x': position.dx,
          'y': position.dy,
          'width': size.width,
          'height': size.height,
        };
      case 'setBounds':
        final args = call.arguments as Map<Object?, Object?>;
        final width = args['width'];
        final height = args['height'];
        if (width is num && height is num) {
          size = Size(width.toDouble(), height.toDouble());
        }
        final x = args['x'];
        final y = args['y'];
        if (x is num && y is num) {
          position = Offset(x.toDouble(), y.toDouble());
        }
        return null;
      case 'getTitleBarHeight':
        return 0;
      default:
        return null;
    }
  }

  void _setFullscreen(bool enabled) {
    if (enabled == fullscreen) return;
    fullscreen = enabled;
    if (enabled) {
      _beforeFullscreen = (size: size, position: position);
      size = _screen;
      position = Offset.zero;
      Timer(
        _transition,
        () => unawaited(_emitWindowEvent('enter-full-screen')),
      );
      return;
    }
    final saved = _beforeFullscreen;
    if (Platform.isWindows && saved != null) {
      size = saved.size;
      position = saved.position;
    }
    Timer(_transition, () {
      if (saved != null) {
        size = saved.size;
        position = saved.position;
      }
      unawaited(_emitWindowEvent('leave-full-screen'));
    });
  }
}

/// Player that records volume writes and can report a metadata title.
final class _RecordingPlayer extends HeadlessPlayerService {
  _RecordingPlayer({this.tagTitle});

  final String? tagTitle;
  final List<double> volumes = <double>[];

  @override
  Future<String?> getProperty(String name) async {
    if (name == 'metadata/by-key/title') return tagTitle;
    return super.getProperty(name);
  }

  @override
  Future<void> setVolume(double volume) async {
    volumes.add(volume);
    await super.setVolume(volume);
  }
}

final class _Shell {
  _Shell(this.win, this.player);

  final _Window win;
  final _RecordingPlayer player;
}

Future<_Shell> _pump(
  WidgetTester tester, {
  PlayableSource? pending,
  String? tagTitle,
}) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices();
  addTearDown(services.settings.dispose);
  final win = _Window()..install();
  final player = _RecordingPlayer(tagTitle: tagTitle);
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: services.debugLog,
      updates: services.updates,
      playerService: player,
      headlessMediaSurface: true,
      initialPendingLoad: pending,
    ),
  );
  await _settle(tester, steps: 12);
  player.volumes.clear();
  return _Shell(win, player);
}

Future<void> _openMore(WidgetTester tester) async {
  await tester.tap(find.byTooltip('More'));
  await _settle(tester, steps: 6);
  expect(find.byWidgetPredicate(_isMenuItem), findsWidgets);
}

Future<void> _pumpTitleBar(WidgetTester tester) async {
  CustomTitleBar.debugWindowControlsOverride = true;
  final visuals = WindowVisuals.fromScheme(
    const ColorScheme.dark(),
    blurEnabled: false,
    blurStrength: 0,
  );
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.dark().copyWith(extensions: [visuals]),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const Scaffold(body: CustomTitleBar(title: 'Track')),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  PlayerScreenHarness.windowManagerCalls.clear();
}

bool _maximizeCalled() => PlayerScreenHarness.windowManagerCalls.any(
  (c) => c.method == 'maximize' || c.method == 'unmaximize',
);

String _textOf(WidgetTester tester, Key key) =>
    tester.widget<Text>(find.byKey(key)).data ?? '';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    _tempDir = Directory.systemTemp.createTempSync('audit12_shell_');
    PlayerScreenHarness.installChannelMocks();
  });

  tearDown(() {
    CustomTitleBar.debugWindowControlsOverride = null;
    MediaSessionService.debugForceNativeBridge = false;
    PlayerScreenHarness.uninstallChannelMocks();
    if (_tempDir.existsSync()) _tempDir.deleteSync(recursive: true);
  });

  tearDownAll(report.write);

  group('Finding 2: shortcuts while the More menu is open', () {
    testWidgets(
      'M10.1 Arrow Down, Space and F do nothing while the menu is open',
      (tester) async {
        final shell = await _pump(
          tester,
          pending: PlayableSource.file(_touch('menu.mp3')),
        );
        await _openMore(tester);
        final playPauses = shell.player.playPauseInvocations;
        final fullscreens = shell.win.of('setFullScreen').length;

        await _press(tester, LogicalKeyboardKey.space);
        await _press(tester, LogicalKeyboardKey.keyF);
        await _press(tester, LogicalKeyboardKey.arrowDown);

        expect(find.byWidgetPredicate(_isMenuItem), findsWidgets);
        expect(shell.player.volumes, isEmpty);
        expect(shell.player.playPauseInvocations, playPauses);
        expect(shell.win.of('setFullScreen').length, fullscreens);
        report.pass('M10.1');
      },
    );

    testWidgets('M10.2 shortcuts work again after the menu closes', (
      tester,
    ) async {
      final shell = await _pump(
        tester,
        pending: PlayableSource.file(_touch('closed.mp3')),
      );
      await _openMore(tester);
      await _press(tester, LogicalKeyboardKey.escape);
      expect(find.byWidgetPredicate(_isMenuItem), findsNothing);

      final playPauses = shell.player.playPauseInvocations;
      await _press(tester, LogicalKeyboardKey.arrowDown);
      await _press(tester, LogicalKeyboardKey.space);
      await _press(tester, LogicalKeyboardKey.keyF);

      expect(shell.player.volumes, isNotEmpty);
      expect(shell.player.playPauseInvocations, playPauses + 1);
      expect(shell.win.fullscreen, isTrue);
      await _flushChromeTimer(tester);
      report.pass('M10.2');
    });
  });

  group('Finding 5: mini-player entry from fullscreen', () {
    testWidgets(
      'M10.3 F, then mini-player, then exit restores the windowed bounds',
      (tester) async {
        final shell = await _pump(
          tester,
          pending: PlayableSource.file(_touch('clip.mp4')),
        );
        await _press(tester, LogicalKeyboardKey.keyF);
        await _settle(tester);
        expect(shell.win.fullscreen, isTrue);

        await _toggleMini(tester);
        expect(find.byType(CompactExitButton), findsOneWidget);
        expect(shell.win.fullscreen, isFalse);

        await _toggleMini(tester);
        expect(shell.win.size, _preSize);
        expect(shell.win.position, _prePosition);
        await _flushChromeTimer(tester);
        report.pass('M10.3');
      },
    );

    testWidgets(
      'M10.3 F, then mini-player, then exit keeps a maximized window maximized',
      (tester) async {
        final shell = await _pump(
          tester,
          pending: PlayableSource.file(_touch('zoom.mp4')),
        );
        shell.win.maximized = true;
        await _press(tester, LogicalKeyboardKey.keyF);
        await _settle(tester);
        expect(shell.win.fullscreen, isTrue);

        await _toggleMini(tester);
        expect(shell.win.fullscreen, isFalse);
        expect(shell.win.maximized, isFalse);

        await _toggleMini(tester);
        expect(shell.win.maximized, isTrue);
        expect(shell.win.of('maximize'), isNotEmpty);
        await _flushChromeTimer(tester);
        report.pass('M10.3');
      },
    );
  });

  group('Finding 11: title bar window buttons and drag', () {
    testWidgets('M10.4 a single click on a window button acts at once', (
      tester,
    ) async {
      await _pumpTitleBar(tester);
      await tester.tapAt(
        tester.getCenter(find.bySemanticsLabel('Minimize window')),
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        PlayerScreenHarness.windowManagerCalls.any(
          (c) => c.method == 'minimize',
        ),
        isTrue,
      );
      report.pass('M10.4');
    });

    testWidgets('M10.4 a double-click on Close closes and does not maximise', (
      tester,
    ) async {
      await _pumpTitleBar(tester);
      final close = tester.getCenter(find.bySemanticsLabel('Close window'));
      await tester.tapAt(close);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(close);
      await tester.pump(const Duration(milliseconds: 400));
      expect(_maximizeCalled(), isFalse);
      expect(
        PlayerScreenHarness.windowManagerCalls.any((c) => c.method == 'close'),
        isTrue,
      );
      report.pass('M10.4');
    });

    testWidgets('M10.5 a double-click on the title area still maximises', (
      tester,
    ) async {
      await _pumpTitleBar(tester);
      final title = tester.getCenter(find.text('Track'));
      await tester.tapAt(title);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(title);
      await tester.pump(const Duration(milliseconds: 400));
      expect(_maximizeCalled(), isTrue);
      report.pass('M10.5');
    });

    testWidgets('M10.5 a drag on the title area still starts a window drag', (
      tester,
    ) async {
      await _pumpTitleBar(tester);
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('Track')),
      );
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.moveBy(const Offset(20, 0));
      await tester.pump();
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        PlayerScreenHarness.windowManagerCalls.any(
          (c) => c.method == 'startDragging',
        ),
        isTrue,
      );
      report.pass('M10.5');
    });

    testWidgets('M10.5 the whole title area is draggable, not just the text', (
      tester,
    ) async {
      await _pumpTitleBar(tester);
      final bar = tester.getRect(find.byType(CustomTitleBar));
      final gesture = await tester.startGesture(
        Offset(bar.center.dx, bar.top + 4),
      );
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.moveBy(const Offset(20, 0));
      await tester.pump();
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        PlayerScreenHarness.windowManagerCalls.any(
          (c) => c.method == 'startDragging',
        ),
        isTrue,
      );
      report.pass('M10.5');
    });
  });

  group('Finding 15: one title without the file extension', () {
    testWidgets('M10.6 an untagged file shows its name without the extension', (
      tester,
    ) async {
      final path = _touch('track.mp3');
      final shell = await _pump(tester, pending: PlayableSource.file(path));
      final osd = PlayerController()..currentSource = PlayableSource.file(path);
      final expected = osd.osdTitle();
      expect(expected, 'track');
      expect(shell.win.titles.last, '$expected$_suffix');
      final bar = tester.widget<CustomTitleBar>(find.byType(CustomTitleBar));
      expect(bar.title, '$expected$_suffix');
      expect(_textOf(tester, const Key('audio-title')), expected);

      await _toggleMini(tester);
      expect(_textOf(tester, const Key('mini-player-title')), expected);
      report.pass('M10.6');
    });

    testWidgets('M10.7 a tagged file shows its tag title', (tester) async {
      final shell = await _pump(
        tester,
        pending: PlayableSource.file(_touch('song.mp3')),
        tagTitle: 'Tagged Song',
      );
      expect(shell.win.titles.last, 'Tagged Song$_suffix');
      expect(_textOf(tester, const Key('audio-title')), 'Tagged Song');

      await _toggleMini(tester);
      expect(_textOf(tester, const Key('mini-player-title')), 'Tagged Song');
      report.pass('M10.7');
    });

    for (final entry in {
      'untagged': (null, 'track.mp3'),
      'tagged': ('Tagged Song', 'Tagged Song'),
    }.entries) {
      testWidgets('M10.8 the media session title is unchanged (${entry.key})', (
        tester,
      ) async {
        final (tag, expected) = entry.value;
        // The OS media session is the native channel on Windows/macOS and
        // MPRIS on Linux; force the native bridge so the payload is covered
        // on every test host.
        MediaSessionService.debugForceNativeBridge = true;
        final sent = <MethodCall>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(PlayerScreenHarness.mediaSessionChannel, (
              call,
            ) async {
              if (call.method == 'update') sent.add(call);
              return null;
            });
        await _pump(
          tester,
          pending: PlayableSource.file(_touch('track.mp3')),
          tagTitle: tag,
        );
        final titled = [
          for (final call in sent)
            if ((call.arguments as Map).containsKey('title')) call,
        ];
        expect(titled, isNotEmpty);
        expect((titled.last.arguments as Map)['title'], expected);
        report.pass('M10.8');
      });
    }
  });
}
