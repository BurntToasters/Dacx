import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:dacx/playback/cli_args_policy.dart';
import 'package:dacx/services/bookmark_service.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/instance_mode_service.dart';
import 'package:dacx/services/open_file_bridge.dart';
import 'package:dacx/services/playlist_service.dart';
import 'package:dacx/services/settings_service.dart';

import '../support/audit10_report.dart';
import '../support/player_screen_harness.dart';

final report = Audit10Report(
  'launch',
  expectedIds: const [
    'M3.1',
    'M3.2',
    'M3.3',
    'M3.4',
    'M3.5',
    'M3.6',
    'M3.7',
    'M4.1',
    'M4.2',
    'M4.3',
    'M4.4',
    'M4.5',
    'M4.6',
    'M18.1',
    'M18.2',
    'M18.3',
    'M18.4',
    'M18.5',
  ],
);

const _liveUrl = 'https://example.com/live/stream.mp3';

late Directory _tempDir;

String _touch(String name) {
  final file = File(p.join(_tempDir.path, name));
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(const []);
  return file.path;
}

List<String> _parse(
  List<String> args, {
  bool isWindows = false,
  bool Function(String)? fileExists,
  int? maxItems = PlaylistService.maxQueueItems,
}) {
  return CliArgsPolicy.parse(
    args,
    isWindows: isWindows,
    fileExists: fileExists ?? (path) => File(path).existsSync(),
    newInstanceFlag: InstanceModeService.newInstanceFlag,
    maxItems: maxItems,
  );
}

Future<({HeadlessPlayerService player, SettingsService settings})> _pumpScreen(
  WidgetTester tester, {
  String? initialFile,
  List<String>? initialQueueFiles,
  Map<String, Object> prefs = const {},
}) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices(prefs: prefs);
  addTearDown(services.settings.dispose);
  final player = HeadlessPlayerService();
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: services.debugLog,
      updates: services.updates,
      playerService: player,
      headlessMediaSurface: true,
      initialFile: initialFile,
      initialQueueFiles: initialQueueFiles,
    ),
  );
  await tester.pumpAndSettle();
  return (player: player, settings: services.settings);
}

Future<void> _settle(WidgetTester tester, {int steps = 8}) async {
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _realIoDelay(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }
}

Future<void> _pressCtrl(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _openQueueDrawer(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Play Queue'));
  await tester.pumpAndSettle();
}

/// Names of queue rows that are shown, ordered top to bottom in the drawer.
Future<List<String>> _queueOrder(
  WidgetTester tester,
  List<String> names,
) async {
  await _openQueueDrawer(tester);
  final drawer = find.byType(Drawer);
  final found = <(String, double)>[];
  for (final name in names) {
    final row = find.descendant(of: drawer, matching: find.text(name));
    if (row.evaluate().isEmpty) continue;
    found.add((name, tester.getTopLeft(row.first).dy));
  }
  found.sort((a, b) => a.$2.compareTo(b.$2));
  return [for (final entry in found) entry.$1];
}

/// Records every bookmark create call so tests can check which paths were captured.
List<String> _recordBookmarks() {
  final created = <String>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(PlayerScreenHarness.bookmarkChannel, (
        call,
      ) async {
        if (call.method == 'create') {
          final args = call.arguments as Map<Object?, Object?>;
          created.add(args['path']! as String);
        }
        return null;
      });
  return created;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const packageInfoChannel = MethodChannel(
    'dev.fluttercommunity.plus/package_info',
  );
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    _tempDir = Directory.systemTemp.createTempSync('audit10_launch_');
    PlayerScreenHarness.installChannelMocks();
    messenger.setMockStreamHandler(
      const EventChannel(OpenFileBridge.eventChannelName),
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger.setMockMethodCallHandler(
      packageInfoChannel,
      (call) async => <String, dynamic>{
        'appName': 'Dacx',
        'packageName': 'run.rosie.dacx',
        'version': '1.0.0',
        'buildNumber': '1',
        'buildSignature': '',
      },
    );
  });

  tearDown(() {
    messenger.setMockStreamHandler(
      const EventChannel(OpenFileBridge.eventChannelName),
      null,
    );
    messenger.setMockMethodCallHandler(packageInfoChannel, null);
    PlayerScreenHarness.uninstallChannelMocks();
    if (_tempDir.existsSync()) _tempDir.deleteSync(recursive: true);
  });

  tearDownAll(report.write);

  group('CliArgsPolicy (failure modes written before the policy)', () {
    testWidgets('M4.6 unsafe CLI paths never reach the filesystem or player', (
      tester,
    ) async {
      final probes = <String>[];
      final rejected = _parse(
        [
          r'\\server\share\song.mp3',
          r'"\\server\share\song.mp3"',
          '//server/share/song.mp3',
          'file://server/share/song.mp3',
          r'\\?\UNC\server\share\song.mp3',
          r'\\?\C:\song.mp3',
          r'\\.\pipe\dacx',
          '//./UNC/server/share/song.mp3',
          '//?/UNC/server/share/song.mp3',
          r'/\server/share/song.mp3',
          r'\/server\share\song.mp3',
          'bad\x00name.mp3',
        ],
        isWindows: true,
        fileExists: (path) {
          probes.add(path);
          return true;
        },
      );
      expect(probes, isEmpty, reason: 'rejection must precede even a stat');
      expect(rejected, isEmpty);
      final env = await _pumpScreen(tester);
      expect(env.player.openCalls, isEmpty);
      report.pass('M4.6');
    });

    test('M3.1 returns every valid argument in the order given', () {
      final a = _touch('a.mp3');
      final b = _touch('b.mp3');
      final c = _touch('c.mp3');
      expect(_parse([b, a, c]), [b, a, c]);
      expect(_parse([a, p.join(_tempDir.path, 'gone.mp3'), c]), [a, c]);
      report.pass('M3.1');
    });

    test('M3.2 skips options, the new-instance flag and blank arguments', () {
      final a = _touch('a.mp3');
      expect(
        _parse([
          '',
          '   ',
          '-',
          '--verbose',
          InstanceModeService.newInstanceFlag,
          a,
        ]),
        [a],
      );
      report.pass('M3.2');
    });

    test(
      'M3.3 drops missing files and keeps supported http and https URLs',
      () {
        final a = _touch('a.mp3');
        final missing = p.join(_tempDir.path, 'missing.mp3');
        expect(_parse([missing, _liveUrl, a]), [_liveUrl, a]);
        expect(_parse(['http://example.com/x.mp3']), [
          'http://example.com/x.mp3',
        ]);
        report.pass('M3.3');
      },
    );

    test('M3.4 caps the result at the queue limit', () {
      final many = [
        for (var i = 0; i < PlaylistService.maxQueueItems + 5; i++)
          '/media/track$i.mp3',
      ];
      final parsed = _parse(many, fileExists: (_) => true);
      expect(parsed.length, PlaylistService.maxQueueItems);
      expect(parsed.first, many.first);
      expect(parsed.last, many[PlaylistService.maxQueueItems - 1]);
      final a = _touch('a.mp3');
      final b = _touch('b.mp3');
      final c = _touch('c.mp3');
      expect(_parse([a, b, c], maxItems: 2), [a, b]);
      report.pass('M3.4');
    });

    test('M4.2 rejects any other scheme:// value on every platform', () {
      const rejected = [
        'lavfi://sine',
        'smb://host/a.mp3',
        'foo://x/y.mp3',
        'https://user:pw@example.com/a.mp3',
      ];
      for (final raw in rejected) {
        for (final windows in [false, true]) {
          expect(
            _parse([raw], isWindows: windows, fileExists: (_) => true),
            isEmpty,
            reason: '$raw windows=$windows',
          );
        }
      }
      report.pass('M4.2');
    });

    test(
      'M4.3 on Windows accepts drive-letter paths only among colon values',
      () {
        expect(
          _parse(['foo:bar.mp3'], isWindows: true, fileExists: (_) => true),
          isEmpty,
        );
        expect(
          _parse([r'C:\music\a.mp3'], isWindows: true, fileExists: (_) => true),
          [r'C:\music\a.mp3'],
        );
        report.pass('M4.3');
      },
    );

    test('M4.4 strips matching quotes and converts file: URIs as before', () {
      final spaced = _touch('a b.mp3');
      // file: URIs decode per host, as main.dart passes Platform.isWindows.
      expect(
        _parse([Uri.file(spaced).toString()], isWindows: Platform.isWindows),
        [spaced],
      );
      expect(_parse(['"$spaced"']), [spaced]);
      expect(_parse(["'$spaced'"]), [spaced]);
      report.pass('M4.4');
    });
  });

  group('PlayerScreen launch', () {
    testWidgets('M4.1 a file named with a colon opens from the command line', (
      tester,
    ) async {
      final show = _touch('Show: Ep 1.mp3');
      final args = _parse([show]);
      expect(args, [show]);
      final env = await _pumpScreen(tester, initialFile: args.single);
      expect(env.player.openCalls.map((c) => c.path), [show]);
      report.pass('M4.1');
    });

    testWidgets(
      'M4.5 a relative path with a colon reaches the player absolute',
      (tester) async {
        final env = await _pumpScreen(tester, initialFile: 'Show: Ep 2.mp3');
        expect(env.player.openCalls.map((c) => c.path), [
          p.normalize(p.absolute('Show: Ep 2.mp3')),
        ]);
        report.pass('M4.5');
      },
    );

    testWidgets(
      'M3.5 the first file opens first and extras queue after it in order',
      (tester) async {
        final one = _touch('one.mp3');
        final two = _touch('two.mp3');
        final three = _touch('three.mp3');
        final env = await _pumpScreen(
          tester,
          initialFile: one,
          initialQueueFiles: [two, three],
        );
        expect(env.player.openAttemptPaths, [one]);
        expect(env.player.openCalls.map((c) => c.path), [one]);
        expect(env.player.openCalls.single.play, isTrue);
        expect(await _queueOrder(tester, ['one.mp3', 'two.mp3', 'three.mp3']), [
          'one.mp3',
          'two.mp3',
          'three.mp3',
        ]);
        report.pass('M3.5');
      },
    );

    testWidgets(
      'M3.6 relative extras become absolute and URLs stay unchanged',
      (tester) async {
        final env = await _pumpScreen(
          tester,
          initialFile: 'rel/one.mp3',
          initialQueueFiles: ['rel/two.mp3', _liveUrl],
        );
        expect(env.player.openCalls.map((c) => c.path), [
          p.normalize(p.absolute('rel/one.mp3')),
        ]);

        await _openQueueDrawer(tester);
        await tester.tap(
          find.descendant(
            of: find.byType(Drawer),
            matching: find.text('two.mp3'),
          ),
        );
        await _settle(tester);
        expect(
          env.player.openCalls.last.path,
          p.normalize(p.absolute('rel/two.mp3')),
        );

        await _openQueueDrawer(tester);
        await tester.tap(
          find
              .descendant(
                of: find.byType(Drawer),
                matching: find.textContaining('stream.mp3'),
              )
              .first,
        );
        await _settle(tester);
        expect(env.player.openCalls.last.path, _liveUrl);
        report.pass('M3.6');
      },
    );

    testWidgets('M3.7 a single-file launch opens that file alone', (
      tester,
    ) async {
      final solo = _touch('solo.mp3');
      final env = await _pumpScreen(tester, initialFile: solo);
      expect(env.player.openCalls.map((c) => c.path), [solo]);
      expect(env.player.openCalls.single.play, isTrue);
      expect(await _queueOrder(tester, ['solo.mp3']), ['solo.mp3']);
      report.pass('M3.7');
    });
  });

  group('Open File multi-select', () {
    testWidgets('M18.1 one picked media file keeps the single-file flow', (
      tester,
    ) async {
      final song = _touch('song.mp3');
      final bookmarks = _recordBookmarks();
      PlayerScreenHarness.filePickerPaths = [song];
      final env = await _pumpScreen(tester);
      await _pressCtrl(tester, LogicalKeyboardKey.keyO);
      await _realIoDelay(tester);
      await _settle(tester);
      expect(env.player.openCalls.map((c) => c.path), [song]);
      // Security-scoped bookmarks exist only on macOS.
      expect(bookmarks, BookmarkService.isSupported ? [song] : isEmpty);
      report.pass('M18.1');
    });

    testWidgets('M18.1 one picked playlist is imported, not queued as a file', (
      tester,
    ) async {
      final first = _touch('first.mp3');
      final second = _touch('second.mp3');
      final list = File(p.join(_tempDir.path, 'mix.m3u'));
      list.writeAsStringSync('$first\n$second\n');
      PlayerScreenHarness.filePickerPaths = [list.path];
      final env = await _pumpScreen(tester);
      await _pressCtrl(tester, LogicalKeyboardKey.keyO);
      await _realIoDelay(tester);
      await _settle(tester);
      expect(env.player.openCalls.map((c) => c.path), [first]);
      expect(
        await _queueOrder(tester, ['first.mp3', 'second.mp3', 'mix.m3u']),
        ['first.mp3', 'second.mp3'],
      );
      report.pass('M18.1');
    });

    testWidgets(
      'M18.2 several picked files play the first and queue the rest in pick order',
      (tester) async {
        final a = _touch('a.mp3');
        final b = _touch('b.mp3');
        final c = _touch('c.mp3');
        final bookmarks = _recordBookmarks();
        PlayerScreenHarness.filePickerPaths = [c, a, b];
        final env = await _pumpScreen(tester);
        await _pressCtrl(tester, LogicalKeyboardKey.keyO);
        await _realIoDelay(tester);
        await _settle(tester);
        expect(env.player.openCalls.map((c) => c.path), [c]);
        expect(env.player.openCalls.single.play, isTrue);
        expect(await _queueOrder(tester, ['a.mp3', 'b.mp3', 'c.mp3']), [
          'c.mp3',
          'a.mp3',
          'b.mp3',
        ]);
        expect(
          bookmarks,
          BookmarkService.isSupported ? containsAll([a, b, c]) : isEmpty,
        );
        report.pass('M18.2');
      },
    );

    testWidgets(
      'M18.3 an unreadable entry is skipped and the rest still queue',
      (tester) async {
        final a = _touch('a.mp3');
        final b = _touch('b.mp3');
        PlayerScreenHarness.filePickerPaths = [a, b];
        PlayerScreenHarness.filePickerUnreadableEntries = 1;
        final env = await _pumpScreen(tester);
        await _pressCtrl(tester, LogicalKeyboardKey.keyO);
        await _realIoDelay(tester);
        await _settle(tester);
        expect(env.player.openCalls.map((c) => c.path), [a]);
        expect(await _queueOrder(tester, ['a.mp3', 'b.mp3']), [
          'a.mp3',
          'b.mp3',
        ]);
        report.pass('M18.3');
      },
    );

    testWidgets('M18.4 cancelling the picker changes nothing', (tester) async {
      final bookmarks = _recordBookmarks();
      PlayerScreenHarness.filePickerPaths = const [];
      final env = await _pumpScreen(tester);
      await _pressCtrl(tester, LogicalKeyboardKey.keyO);
      await _realIoDelay(tester);
      await _settle(tester);
      expect(env.player.openCalls, isEmpty);
      expect(env.settings.lastOpenDirectory, isNull);
      expect(bookmarks, isEmpty);
      expect(await _queueOrder(tester, ['a.mp3']), isEmpty);
      report.pass('M18.4');
    });

    testWidgets(
      'M18.5 a playlist inside a multi-file pick is not queued as media',
      (tester) async {
        final inList = _touch('in-list.mp3');
        final list = File(p.join(_tempDir.path, 'mix.m3u'));
        list.writeAsStringSync('$inList\n');
        final media = _touch('media.mp3');
        PlayerScreenHarness.filePickerPaths = [list.path, media];
        final env = await _pumpScreen(tester);
        await _pressCtrl(tester, LogicalKeyboardKey.keyO);
        await _realIoDelay(tester);
        await _settle(tester);
        expect(env.player.openCalls.map((c) => c.path), [media]);
        expect(
          await _queueOrder(tester, ['in-list.mp3', 'mix.m3u', 'media.mp3']),
          ['media.mp3'],
        );
        report.pass('M18.5');
      },
    );
  });
}
