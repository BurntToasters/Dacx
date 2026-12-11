import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/models/playable_source.dart';
import 'package:dacx/playback/m3u_playlist.dart';
import 'package:dacx/playback/playback_controller.dart';
import 'package:dacx/playback/player_audio_session.dart';
import 'package:dacx/playback/player_controller.dart';
import 'package:dacx/playback/playlist_sniff.dart';
import 'package:dacx/playback/resume_playback_policy.dart';
import 'package:dacx/screens/player/media_session_coordinator.dart';
import 'package:dacx/screens/player/player_file_pickers.dart';
import 'package:dacx/screens/player/source_load_coordinator.dart';
import 'package:dacx/screens/player/track_chapter_controller.dart';
import 'package:dacx/services/advanced_playback_controller.dart';
import 'package:dacx/services/debug_log_service.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/idle_inhibit_service.dart';
import 'package:dacx/services/media_session_service.dart';
import 'package:dacx/services/open_file_bridge.dart';
import 'package:dacx/services/path_probe.dart';
import 'package:dacx/services/playlist_service.dart';
import 'package:dacx/services/seek_preview_service.dart';
import 'package:dacx/services/settings_service.dart';
import 'package:dacx/widgets/queue_item_tile.dart';

import '../support/audit12_report.dart';
import '../support/player_screen_harness.dart';

const _packageInfoChannel = MethodChannel(
  'dev.fluttercommunity.plus/package_info',
);
const _openEventChannel = EventChannel(OpenFileBridge.eventChannelName);
const _openButtonKey = Key('open-folder-transport-button');
const _movieLength = Duration(minutes: 2);
final _en = lookupAppLocalizations(const Locale('en'));

late Directory _tempDir;
MockStreamHandlerEventSink? _openSink;

String _write(String name, String content) {
  final file = File(p.join(_tempDir.path, name));
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(content);
  return p.normalize(file.path);
}

String _touch(String name) => _write(name, '');

String _folderWith(String name, List<String> files) {
  final dir = Directory(p.join(_tempDir.path, name))
    ..createSync(recursive: true);
  for (final file in files) {
    File(p.join(dir.path, file)).writeAsBytesSync(const []);
  }
  return dir.path;
}

/// Serves folders from a script in call order and writes saves to the
/// harness save path.
final class _ScriptedPicker extends FilePickerPlatform {
  _ScriptedPicker(this.folders);

  final List<String> folders;

  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    String? initialDirectory,
    AndroidOptions androidOptions = const AndroidOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    if (folders.isEmpty) return null;
    return folders.removeAt(0);
  }

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileSaving,
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    final path = PlayerScreenHarness.filePickerSavePath;
    if (path == null) return null;
    File(path).writeAsBytesSync(bytes);
    return Uri.file(path);
  }
}

final class _Env {
  _Env(this.player, this.settings, this.osdLog);

  final HeadlessPlayerService player;
  final SettingsService settings;
  final List<String> osdLog;

  List<String> get opened =>
      player.openCalls.map((c) => c.path).toList(growable: false);

  /// Simulates Open With: the native bridge sends a path on the event channel.
  void openWith(String path) => _openSink!.success(path);
}

Future<void> _settle(WidgetTester tester, {int steps = 8}) async {
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Lets real isolate work finish. [step] is the fake time per round.
Future<void> _waitUntil(
  WidgetTester tester,
  bool Function() done, {
  void Function()? each,
  Duration step = const Duration(milliseconds: 50),
  int rounds = 200,
}) async {
  for (var i = 0; i < rounds && !done(); i++) {
    each?.call();
    await tester.pump(step);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
  await tester.pump();
}

/// Pumps fake time only, so isolate work stays pending.
Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() done, {
  Duration step = const Duration(milliseconds: 50),
  int rounds = 40,
}) async {
  for (var i = 0; i < rounds && !done(); i++) {
    await tester.pump(step);
  }
}

void _noopMediaLog(
  String event, {
  DebugLogCategory category = DebugLogCategory.playback,
  String? message,
  DebugSeverity severity = DebugSeverity.info,
}) {}

void _noopTrackLog(
  String event, {
  String? message,
  Map<String, Object?> Function()? detailsBuilder,
  DebugSeverity severity = DebugSeverity.info,
}) {}

void _noopSourceLog(
  String event, {
  DebugLogCategory category = DebugLogCategory.playback,
  String? message,
  Map<String, Object?> Function()? detailsBuilder,
  DebugSeverity severity = DebugSeverity.info,
}) {}

final class _LoadRig {
  _LoadRig(this.coordinator, this.player, this.messages);

  final SourceLoadCoordinator coordinator;
  final HeadlessPlayerService player;
  final List<String> messages;
}

/// A coordinator outside the screen harness, so [headless] can be false.
Future<_LoadRig> _loadRig({bool headless = false}) async {
  final services = await PlayerScreenHarness.createServices();
  addTearDown(services.settings.dispose);
  final settings = services.settings;
  final player = HeadlessPlayerService();
  addTearDown(player.dispose);
  final playback = PlaybackController();
  addTearDown(playback.dispose);
  final playerState = PlayerController();
  addTearDown(playerState.dispose);
  final playlist = PlaylistService();
  addTearDown(playlist.dispose);
  final seekPreview = SeekPreviewService();
  addTearDown(seekPreview.dispose);
  final media = MediaSessionCoordinator(
    settings: settings,
    playerService: player,
    mediaSession: MediaSessionService(debugLog: services.debugLog),
    idleInhibit: IdleInhibitService(),
    player: playerState,
    playback: playback,
    log: _noopMediaLog,
    isMounted: () => true,
    isDisposed: () => false,
    update: (fn) => fn(),
    onStop: () async {},
    onAdvancePlaylist: (_) async {},
    onSetShuffle: (_) {},
    onQuitRequest: () => null,
  );
  addTearDown(media.dispose);
  final advanced = AdvancedPlaybackController(
    settings: settings,
    player: player,
  );
  addTearDown(advanced.dispose);
  final pickers = PlayerFilePickers(settings: settings, restoreFocus: () {});
  final tracks = TrackChapterController(
    settings: settings,
    playerService: player,
    audioSession: PlayerAudioSession(
      playerService: player,
      settings: settings,
      player: playerState,
    ),
    player: playerState,
    playback: playback,
    pickers: pickers,
    log: _noopTrackLog,
    isMounted: () => true,
    isDisposed: () => false,
    update: (fn) => fn(),
    l10n: () => _en,
    showOsd: (_) {},
    showMessage: (_) {},
    syncIdleInhibit: () {},
    captureBookmark: (_) async {},
    reloadSourceForMixChange: (_) async {},
    refreshMetadata: (_) async {},
  );
  final messages = <String>[];
  final coordinator = SourceLoadCoordinator(
    settings: settings,
    playerService: player,
    playback: playback,
    player: playerState,
    playlist: playlist,
    media: media,
    tracks: tracks,
    pickers: pickers,
    advancedPlayback: advanced,
    seekPreview: seekPreview,
    log: _noopSourceLog,
    isMounted: () => true,
    isDisposed: () => false,
    isHeadlessMedia: () => headless,
    update: (fn) => fn(),
    l10n: () => _en,
    showOsd: (_) {},
    showMessage: messages.add,
  );
  return _LoadRig(coordinator, player, messages);
}

Future<_Env> _pump(
  WidgetTester tester, {
  Map<String, Object> prefs = const {},
  void Function(SettingsService settings)? seed,
  List<String>? drops,
  String? initialFile,
  List<PlayableSource>? playlist,
}) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices(prefs: prefs);
  addTearDown(services.settings.dispose);
  seed?.call(services.settings);
  final player = HeadlessPlayerService();
  final osd = ValueNotifier<String?>(null);
  addTearDown(osd.dispose);
  final osdLog = <String>[];
  osd.addListener(() {
    final message = osd.value;
    if (message != null) osdLog.add(message);
  });
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: services.debugLog,
      updates: services.updates,
      playerService: player,
      headlessMediaSurface: true,
      initialDropPaths: drops,
      initialFile: initialFile,
      initialPlaylistSources: playlist,
      osdMessageProbe: osd,
    ),
  );
  await _settle(tester);
  return _Env(player, services.settings, osdLog);
}

void _emitMovieLength(_Env env) => env.player.emitDuration(_movieLength);

final _resumedAt5s = _en.osdResumedAt(
  ResumePlaybackPolicy.formatHms(const Duration(milliseconds: 5000)),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final report = Audit12Report(
    'load',
    expectedIds: const [
      'M8.1',
      'M8.2',
      'M8.3',
      'M8.4',
      'M8.5',
      'M8.6',
      'M8.7',
      'M8.8',
    ],
  );
  tearDownAll(report.write);

  setUp(() {
    _tempDir = Directory.systemTemp.createTempSync('dacx_a12_load_');
    PlayerScreenHarness.installChannelMocks();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockStreamHandler(
      _openEventChannel,
      MockStreamHandler.inline(
        onListen: (_, events) {
          _openSink = events;
        },
      ),
    );
    messenger.setMockMethodCallHandler(
      _packageInfoChannel,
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
    _openSink = null;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockStreamHandler(_openEventChannel, null);
    messenger.setMockMethodCallHandler(_packageInfoChannel, null);
    PlayerScreenHarness.uninstallChannelMocks();
    if (_tempDir.existsSync()) _tempDir.deleteSync(recursive: true);
  });

  group('F9 playlist sniff', () {
    testWidgets(
      'M8.1 a plain .m3u8 drop is imported as a queue, not mpv media',
      (tester) async {
        final first = _touch('first.mp3');
        final second = _touch('second.mp3');
        final list = _write('list.m3u8', '#EXTM3U\n$first\n$second\n');
        final env = await _pump(tester, drops: [list]);
        await _waitUntil(tester, () => env.opened.isNotEmpty);
        expect(env.opened, [first]);
        report.pass('M8.1');
      },
    );

    testWidgets('M8.1 an HLS .m3u8 with #EXT-X- tags plays as media', (
      tester,
    ) async {
      final segment = _touch('segment.mp3');
      final hls = _write(
        'live.m3u8',
        '#EXTM3U\n#EXT-X-TARGETDURATION:10\n#EXTINF:10,\n$segment\n',
      );
      final env = await _pump(tester, drops: [hls]);
      await _waitUntil(tester, () => env.opened.isNotEmpty);
      expect(env.opened, [hls]);
      report.pass('M8.1');
    });

    test(
      'M8.2 a .mp4 whose head is #EXTM3U is plain, and only 4 KiB is read',
      () async {
        final disguised = _write('clip.mp4', '#EXTM3U\n/tmp/x.mp3\n');
        expect(await PlaylistSniff.probeFile(disguised), PlaylistKind.plain);
        expect(await M3uPlaylist.isImportablePlaylist(disguised), isFalse);
        expect(await PathProbe.readHead(disguised, 4096), isNotNull);
        final missing = p.join(_tempDir.path, 'missing.mp4');
        expect(await PathProbe.readHead(missing, 4096), isNull);
        expect(await PathProbe.readHead(_tempDir.path, 4096), isNull);
        expect(
          PlaylistSniff.kindOf(utf8.encode('\uFEFF  \r\n#EXTM3U\n')),
          PlaylistKind.plain,
        );
        expect(
          PlaylistSniff.kindOf(utf8.encode('[PlayList]\nFile1=a.mp3\n')),
          PlaylistKind.plain,
        );
        expect(
          PlaylistSniff.kindOf(utf8.encode('#EXTM3U\n#EXT-X-VERSION:3\n')),
          PlaylistKind.hls,
        );
        expect(
          PlaylistSniff.kindOf(utf8.encode('ftypmp42 media data')),
          PlaylistKind.none,
        );
        expect(PlaylistSniff.kindOf(const []), PlaylistKind.none);
        final padded = utf8.encode(
          '#EXTM3U\n${'#' * 4200}\n#EXT-X-VERSION:3\n',
        );
        expect(PlaylistSniff.kindOf(padded), PlaylistKind.plain);
        report.pass('M8.2');
      },
    );

    test(
      'M8.2 a local .mp4 with a playlist head is refused before mpv',
      () async {
        final disguised = _write('clip.mp4', '#EXTM3U\n/tmp/x.mp3\n');
        final rig = await _loadRig();
        await rig.coordinator.loadSource(PlayableSource.file(disguised));
        expect(rig.player.openAttemptPaths, isEmpty);
        expect(rig.messages, contains(_en.snackInvalidFilePath));
        report.pass('M8.2');
      },
    );

    testWidgets(
      'M8.3 unsafe entries inside a plain .m3u8 never reach the queue',
      (tester) async {
        final safe = _touch('safe.mp3');
        final list = _write(
          'mixed.m3u8',
          '#EXTM3U\nlavfi://sine\n${r'\\server\share\x.mp3'}\nedl://file.mp3\n$safe\n',
        );
        final env = await _pump(tester, drops: [list]);
        await _waitUntil(tester, () => env.opened.isNotEmpty);
        expect(env.opened, [safe]);
        report.pass('M8.3');
      },
    );

    testWidgets(
      'M8.3 colon names stay relative while protocol URIs are refused',
      (tester) async {
        final first = _write('colon/Re: Intro.mp3', '');
        final second = _write('colon/CD1: Track.mp3', '');
        final list = _write(
          'colon/names.m3u',
          'Re: Intro.mp3\nCD1: Track.mp3\nlavfi://sine\n',
        );
        final env = await _pump(tester, drops: [list]);
        await _waitUntil(tester, () => env.opened.isNotEmpty);
        expect(env.opened, [first]);
        await tester.tap(find.byTooltip(_en.tooltipPlayQueue));
        await _settle(tester, steps: 8);
        final keys = tester
            .widgetList<QueueItemTile>(find.byType(QueueItemTile))
            .map((tile) => (tile.key! as ValueKey<String>).value)
            .toList();
        expect(keys, ['queue-0-$first', 'queue-1-$second']);
        expect(keys.where((key) => key.contains('lavfi')), isEmpty);
        report.pass('M8.3');
      },
    );
  });

  group('F8 folder scans', () {
    testWidgets(
      'M8.4 a scan that ends after another load started only appends',
      (tester) async {
        final folder = _folderWith('scan-a', ['a1.mp3', 'a2.mp3']);
        final single = _touch('single.mp3');
        FilePickerPlatform.instance = _ScriptedPicker([folder]);
        final env = await _pump(
          tester,
          playlist: [PlayableSource.file(single)],
        );
        await tester.tap(find.byKey(_openButtonKey));
        await _settle(tester, steps: 3);
        await tester.tap(find.byTooltip(_en.tooltipPlayQueue));
        await _settle(tester, steps: 8);
        await tester.tap(find.text(p.basename(single)));
        await _pumpUntil(tester, () => env.opened.contains(single));
        expect(env.opened, [single]);
        await _waitUntil(
          tester,
          () => env.osdLog.contains(_en.osdAddedMultipleToQueue(2)),
          rounds: 60,
        );
        expect(env.opened, [single]);
        report.pass('M8.4');
      },
    );

    testWidgets('M8.5 an older overlapping scan is dropped', (tester) async {
      final folderA = _folderWith('scan-a', ['a1.mp3']);
      final folderB = _folderWith('scan-b', ['b1.mp3']);
      FilePickerPlatform.instance = _ScriptedPicker([folderA, folderB]);
      final env = await _pump(tester);
      await tester.tap(find.byKey(_openButtonKey));
      await _settle(tester, steps: 3);
      await tester.tap(find.byKey(_openButtonKey));
      await _settle(tester, steps: 3);
      final bFile = p.join(folderB, 'b1.mp3');
      await _waitUntil(tester, () => env.opened.contains(bFile));
      await _waitUntil(tester, () => false, rounds: 30);
      expect(env.opened, [bFile]);
      report.pass('M8.5');
    });

    testWidgets('M8.6 a scan slower than 400 ms shows that it is scanning', (
      tester,
    ) async {
      final folder = _folderWith('slow', ['s1.mp3', 's2.mp3']);
      FilePickerPlatform.instance = _ScriptedPicker([folder]);
      final env = await _pump(tester);
      await tester.tap(find.byKey(_openButtonKey));
      await _settle(tester, steps: 2);
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.text(_en.snackScanningFolder), findsOneWidget);
      await _waitUntil(tester, () => env.opened.isNotEmpty);
      report.pass('M8.6');
    });

    testWidgets(
      'M8.6 a scan that ends within 400 ms shows no scanning message',
      (tester) async {
        final folder = _folderWith('quick', ['q1.mp3', 'q2.mp3']);
        FilePickerPlatform.instance = _ScriptedPicker([folder]);
        final env = await _pump(tester);
        await tester.tap(find.byKey(_openButtonKey));
        await _waitUntil(
          tester,
          () => env.opened.isNotEmpty,
          step: Duration.zero,
        );
        expect(find.text(_en.snackScanningFolder), findsNothing);
        report.pass('M8.6');
      },
    );
  });

  group('F26 and F28', () {
    testWidgets(
      'M8.7 saving a queue with a network item says how many were left out',
      (tester) async {
        final local = _touch('local.mp3');
        const unc = r'\\localhost\dacx_unc_test\music\song.mp3';
        final out = p.join(_tempDir.path, 'queue.m3u');
        PlayerScreenHarness.filePickerSavePath = out;
        FilePickerPlatform.instance = _ScriptedPicker(const []);
        await _pump(
          tester,
          playlist: [PlayableSource.file(local), PlayableSource.file(unc)],
        );
        await tester.tap(find.byTooltip('Play Queue'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip(_en.buttonSavePlaylist));
        await _settle(tester, steps: 12);
        expect(
          find.text(_en.snackPlaylistExportSavedSkipped(1)),
          findsOneWidget,
        );
        expect(File(out).readAsStringSync(), isNot(contains('song.mp3')));
        report.pass('M8.7');
      },
    );

    testWidgets('M8.8 Open With on the playing file restarts at zero', (
      tester,
    ) async {
      final movie = _touch('movie.mp4');
      final env = await _pump(
        tester,
        prefs: const {'playback_auto_play': true},
        initialFile: movie,
      );
      await _waitUntil(
        tester,
        () => env.opened.isNotEmpty,
        each: () => _emitMovieLength(env),
      );
      env.settings.saveResumePosition(movie, 5000);
      env.openWith(movie);
      await _waitUntil(
        tester,
        () => env.opened.length == 2,
        each: () => _emitMovieLength(env),
      );
      await _waitUntil(
        tester,
        () => false,
        each: () => _emitMovieLength(env),
        rounds: 40,
      );
      expect(env.opened, [movie, movie]);
      expect(env.osdLog, isNot(contains(_resumedAt5s)));
      await tester.pump(const Duration(seconds: 1));
      report.pass('M8.8');
    });

    testWidgets(
      'M8.8 control: a file with a stored position resumes on first open',
      (tester) async {
        final movie = _touch('movie.mp4');
        final env = await _pump(
          tester,
          prefs: const {'playback_auto_play': true},
          seed: (settings) => settings.saveResumePosition(movie, 5000),
          initialFile: movie,
        );
        await _waitUntil(
          tester,
          () => env.osdLog.contains(_resumedAt5s),
          each: () => _emitMovieLength(env),
        );
        expect(env.osdLog, contains(_resumedAt5s));
        await tester.pump(const Duration(seconds: 1));
        report.pass('M8.8');
      },
    );
  });
}
