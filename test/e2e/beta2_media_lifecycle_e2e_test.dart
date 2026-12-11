import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/models/playable_source.dart';
import 'package:dacx/playback/playback_controller.dart';
import 'package:dacx/playback/player_audio_session.dart';
import 'package:dacx/playback/player_controller.dart';
import 'package:dacx/screens/player/media_session_coordinator.dart';
import 'package:dacx/screens/player/player_file_pickers.dart';
import 'package:dacx/screens/player/source_load_coordinator.dart';
import 'package:dacx/screens/player/track_chapter_controller.dart';
import 'package:dacx/screens/player/widgets/player_bottom_dock.dart';
import 'package:dacx/services/advanced_playback_controller.dart';
import 'package:dacx/services/debug_log_service.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/idle_inhibit_service.dart';
import 'package:dacx/services/media_session_service.dart';
import 'package:dacx/services/playlist_service.dart';
import 'package:dacx/services/seek_preview_service.dart';
import 'package:dacx/services/settings_service.dart';
import 'package:dacx/services/update_service.dart';

import '../support/audit9_report.dart';
import '../support/player_screen_harness.dart';

/// Beta.2 report: same shape as audit9 plus the candidate version and an
/// explicit completeness flag.
final class _Beta2Report extends Audit9Report {
  _Beta2Report(super.area, {required super.expectedIds});

  static const schemaIdValue = 'dacx.e2e.beta2.media-lifecycle.v1';
  static const candidateVersion = '1.1.0-beta.2';

  @override
  String get filePrefix => 'beta2';

  @override
  String get schemaId => schemaIdValue;

  @override
  Map<String, Object?> toJson() {
    final json = super.toJson();
    final missing = json['missing'] as List<Object?>;
    return {
      ...json,
      'version': candidateVersion,
      'scenario_complete': missing.isEmpty,
    };
  }
}

final report = _Beta2Report(
  'media-lifecycle',
  expectedIds: const [
    'B2-7.1',
    'B2-7.2',
    'B2-7.3',
    'B2-7.4',
    'B2-7.5',
    'B2-7.6',
    'B2-7.7',
    'B2-7.8',
    'B2-7.9',
    'B2-7.10',
    'B2-8.1',
    'B2-8.2',
    'B2-8.3',
    'B2-8.4',
    'B2-8.5',
  ],
);

late Directory _tempDir;
final List<String> _resolvedBookmarks = <String>[];

String _fileIn(Directory dir, String name) {
  final file = File(p.join(dir.path, name));
  file.parent.createSync(recursive: true);
  file.writeAsStringSync('');
  return file.path;
}

String _bookmarkFor(String path) => 'bm:$path';

/// Models the macOS bookmark channel with deterministic tokens. The harness
/// installs a null handler; this handler lets queue loads resolve and refresh
/// the seeded bookmarks without touching real security scopes.
void _installBookmarkMock() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(PlayerScreenHarness.bookmarkChannel, (
    call,
  ) async {
    final args = call.arguments;
    final path = args is Map ? args['path'] as String? : null;
    final bookmark = args is Map ? args['bookmark'] as String? : null;
    switch (call.method) {
      case 'create':
        return path == null || path.isEmpty ? null : _bookmarkFor(path);
      case 'resolveAndStart':
        if (bookmark == null || !bookmark.startsWith('bm:')) return null;
        final resolved = bookmark.substring('bm:'.length);
        if (resolved.isEmpty) return null;
        _resolvedBookmarks.add(bookmark);
        return <String, Object?>{
          'path': resolved,
          'token': 'tok:$resolved',
          'stale': false,
        };
      case 'stop':
        return null;
    }
    return null;
  });
}

Future<void> _settle(WidgetTester tester, {int steps = 10}) async {
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _waitUntil(
  WidgetTester tester,
  bool Function() done, {
  Duration step = const Duration(milliseconds: 50),
  int rounds = 120,
}) async {
  for (var i = 0; i < rounds && !done(); i++) {
    await tester.pump(step);
  }
  await tester.pump();
}

Future<void> _pressOpen(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyDownEvent(LogicalKeyboardKey.keyO);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.keyO);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
}

Future<void> _openPicked(WidgetTester tester) async {
  await _pressOpen(tester);
  await _settle(tester);
}

final class _BookmarkEnv {
  _BookmarkEnv(this.settings, this.player, this.debugLog, this.updates);

  final SettingsService settings;
  final HeadlessPlayerService player;
  final DebugLogService debugLog;
  final UpdateService updates;
}

Future<_BookmarkEnv> _mountBookmarkPlayer(
  WidgetTester tester, {
  PlayableSource? initialLoadedSource,
  List<PlayableSource>? initialPlaylistSources,
}) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  final services = await PlayerScreenHarness.createServices();
  addTearDown(services.settings.dispose);
  final player = HeadlessPlayerService();
  await tester.pumpWidget(
    PlayerScreenHarness.wrap(
      settings: services.settings,
      debugLog: services.debugLog,
      updates: services.updates,
      playerService: player,
      headlessMediaSurface: true,
      initialLoadedSource: initialLoadedSource,
      initialPlaylistSources: initialPlaylistSources,
    ),
  );
  await _settle(tester);
  return _BookmarkEnv(
    services.settings,
    player,
    services.debugLog,
    services.updates,
  );
}

PlaylistService _queue(WidgetTester tester) =>
    tester.widget<PlayerBottomDock>(find.byType(PlayerBottomDock)).playlist!;

void _seedExactBookmarks(SettingsService settings, Iterable<String> paths) {
  for (final path in paths) {
    settings.setFileBookmark(path, _bookmarkFor(path));
  }
}

void _noopMediaLog(
  String event, {
  DebugLogCategory category = DebugLogCategory.playback,
  String? message,
  DebugSeverity severity = DebugSeverity.info,
}) {}

final class _LifecycleFlags {
  bool mounted = true;
  bool disposed = false;
}

final class _GatedPlayer extends HeadlessPlayerService {
  final Map<String, String> metadata = <String, String>{};
  Completer<void>? metadataGate;
  Completer<void>? screenshotGate;
  int metadataReads = 0;

  @override
  Future<String?> getProperty(String name) async {
    if (!name.startsWith('metadata/by-key/')) {
      return super.getProperty(name);
    }
    final value = metadata[name];
    metadataReads++;
    final gate = metadataGate;
    if (gate != null) await gate.future;
    return value;
  }

  @override
  Future<Uint8List?> screenshot({String format = 'image/jpeg'}) async {
    final gate = screenshotGate;
    if (gate != null) await gate.future;
    return Uint8List.fromList(const [0xFF, 0xD8, 0xFF]);
  }
}

final class _RecordingMediaSession extends MediaSessionService {
  _RecordingMediaSession({required super.debugLog});

  final List<Map<String, Object?>> updates = <Map<String, Object?>>[];

  @override
  Future<void> updateMetadata({
    required String title,
    String? artist,
    String? album,
    Duration? duration,
    String? artUri,
    String? trackIdentity,
    bool? isAudio,
  }) async {
    updates.add(<String, Object?>{
      'title': title,
      'artist': artist,
      'album': album,
      'duration': duration,
      'artUri': artUri,
      'trackIdentity': trackIdentity,
      'isAudio': isAudio,
    });
  }

  @override
  Future<void> clear() async {}

  @override
  Future<void> dispose() async {}
}

final class _MediaRig {
  _MediaRig({
    required this.settings,
    required this.player,
    required this.state,
    required this.playback,
    required this.session,
    required this.media,
    required this.flags,
  });

  final SettingsService settings;
  final _GatedPlayer player;
  final PlayerController state;
  final PlaybackController playback;
  final _RecordingMediaSession session;
  final MediaSessionCoordinator media;
  final _LifecycleFlags flags;
}

Future<_MediaRig> _mediaRig() async {
  final services = await PlayerScreenHarness.createServices();
  addTearDown(services.settings.dispose);
  final player = _GatedPlayer();
  final state = PlayerController();
  final playback = PlaybackController();
  final session = _RecordingMediaSession(debugLog: services.debugLog);
  final flags = _LifecycleFlags();
  final media = MediaSessionCoordinator(
    settings: services.settings,
    playerService: player,
    mediaSession: session,
    idleInhibit: IdleInhibitService(),
    player: state,
    playback: playback,
    log: _noopMediaLog,
    isMounted: () => flags.mounted,
    isDisposed: () => flags.disposed,
    update: (fn) => fn(),
    onStop: () async {},
    onAdvancePlaylist: (_) async {},
    onSetShuffle: (_) {},
    onQuitRequest: () => null,
  );
  addTearDown(media.dispose);
  addTearDown(player.dispose);
  addTearDown(playback.dispose);
  addTearDown(state.dispose);
  return _MediaRig(
    settings: services.settings,
    player: player,
    state: state,
    playback: playback,
    session: session,
    media: media,
    flags: flags,
  );
}

Future<void> _drain([int rounds = 24]) async {
  for (var i = 0; i < rounds; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Future<void> _waitForAsync(bool Function() done, {int rounds = 400}) async {
  for (var i = 0; i < rounds && !done(); i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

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

final class _QueueRig {
  _QueueRig({
    required this.settings,
    required this.player,
    required this.playback,
    required this.coordinator,
  });

  final SettingsService settings;
  final HeadlessPlayerService player;
  final PlaybackController playback;
  final SourceLoadCoordinator coordinator;
}

/// A detached coordinator rig for queue-disposal paths that a mounted screen
/// cannot reach.
Future<_QueueRig> _queueRig() async {
  final services = await PlayerScreenHarness.createServices();
  addTearDown(services.settings.dispose);
  final settings = services.settings;
  final player = HeadlessPlayerService();
  final playback = PlaybackController();
  final state = PlayerController();
  final playlist = PlaylistService();
  final advanced = AdvancedPlaybackController(
    settings: settings,
    player: player,
  );
  final seek = SeekPreviewService();
  final media = MediaSessionCoordinator(
    settings: settings,
    playerService: player,
    mediaSession: MediaSessionService(debugLog: services.debugLog),
    idleInhibit: IdleInhibitService(),
    player: state,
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
  final pickers = PlayerFilePickers(settings: settings, restoreFocus: () {});
  final tracks = TrackChapterController(
    settings: settings,
    playerService: player,
    audioSession: PlayerAudioSession(
      playerService: player,
      settings: settings,
      player: state,
    ),
    player: state,
    playback: playback,
    pickers: pickers,
    log: _noopTrackLog,
    isMounted: () => true,
    isDisposed: () => false,
    update: (fn) => fn(),
    l10n: () => lookupAppLocalizations(const Locale('en')),
    showOsd: (_) {},
    showMessage: (_) {},
    syncIdleInhibit: () {},
    captureBookmark: (_) async {},
    reloadSourceForMixChange: (_) async {},
    refreshMetadata: (_) async {},
  );
  final coordinator = SourceLoadCoordinator(
    settings: settings,
    playerService: player,
    playback: playback,
    player: state,
    playlist: playlist,
    media: media,
    tracks: tracks,
    pickers: pickers,
    advancedPlayback: advanced,
    seekPreview: seek,
    log: _noopSourceLog,
    isMounted: () => true,
    isDisposed: () => false,
    isHeadlessMedia: () => true,
    update: (fn) => fn(),
    l10n: () => lookupAppLocalizations(const Locale('en')),
    showOsd: (_) {},
    showMessage: (_) {},
  );
  addTearDown(playlist.dispose);
  addTearDown(playback.dispose);
  addTearDown(state.dispose);
  addTearDown(player.dispose);
  addTearDown(advanced.dispose);
  addTearDown(seek.dispose);
  addTearDown(media.dispose);
  addTearDown(coordinator.dispose);
  return _QueueRig(
    settings: settings,
    player: player,
    playback: playback,
    coordinator: coordinator,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDownAll(report.write);

  setUp(() {
    _tempDir = Directory.systemTemp.createTempSync('dacx_beta2_media_');
    _resolvedBookmarks.clear();
    PlayerScreenHarness.installChannelMocks();
    _installBookmarkMock();
  });

  tearDown(() {
    PlayerScreenHarness.uninstallChannelMocks();
    if (_tempDir.existsSync()) _tempDir.deleteSync(recursive: true);
  });

  group('F7 queued bookmarks', () {
    testWidgets(
      'B2-7.1/B2-7.2 first queued load keeps later exact bookmarks through '
      'the pre-commit prune',
      (tester) async {
        final firstDir = Directory(p.join(_tempDir.path, 'picked-a'))
          ..createSync();
        final secondDir = Directory(p.join(_tempDir.path, 'picked-b'))
          ..createSync();
        final first = _fileIn(firstDir, 'first.mp3');
        final second = _fileIn(secondDir, 'second.mp3');
        final third = _fileIn(secondDir, 'third.mp3');
        final unrelated = p.join(_tempDir.path, 'unrelated', 'other.mp3');

        final env = await _mountBookmarkPlayer(tester);
        _seedExactBookmarks(env.settings, [first, second, third]);
        env.settings.setFileBookmark(unrelated, 'unrelated-bm');

        String? secondBeforeCommit;
        void listener() {
          if (env.settings.recentFiles.isEmpty) return;
          if (env.settings.recentFiles.first != first) return;
          secondBeforeCommit ??= env.settings.fileBookmark(second);
        }

        env.settings.addListener(listener);
        PlayerScreenHarness.filePickerPaths = [first, second, third];
        await _openPicked(tester);
        await _waitUntil(
          tester,
          () => _queue(tester).length == 3 && env.player.openCalls.isNotEmpty,
        );
        env.settings.removeListener(listener);

        expect(_queue(tester).items.map((source) => source.value), [
          first,
          second,
          third,
        ]);
        expect(secondBeforeCommit, _bookmarkFor(second));
        expect(env.settings.fileBookmark(first), _bookmarkFor(first));
        expect(env.settings.fileBookmark(second), _bookmarkFor(second));
        expect(env.settings.fileBookmark(third), _bookmarkFor(third));
        expect(env.settings.fileBookmark(unrelated), isNull);
        report.pass('B2-7.1');
        report.pass('B2-7.2');
      },
    );

    testWidgets(
      'B2-7.3 folder bookmark covers queued descendants until they leave',
      (tester) async {
        final firstDir = Directory(p.join(_tempDir.path, 'folder-a'))
          ..createSync();
        final folder = Directory(p.join(_tempDir.path, 'folder-b'))
          ..createSync();
        final first = _fileIn(firstDir, 'first.mp3');
        final second = _fileIn(folder, 'second.mp3');
        final third = _fileIn(folder, 'third.mp3');

        final env = await _mountBookmarkPlayer(tester);
        _seedExactBookmarks(env.settings, [first, second, third]);
        env.settings.setFileBookmark(folder.path, 'folder-bm');

        PlayerScreenHarness.filePickerPaths = [first, second, third];
        await _openPicked(tester);
        await _waitUntil(
          tester,
          () => _queue(tester).length == 3 && env.player.openCalls.isNotEmpty,
        );

        // Only the folder key covers these two now.
        env.settings.removeFileBookmark(second);
        env.settings.removeFileBookmark(third);
        expect(env.settings.fileBookmark(folder.path), 'folder-bm');

        env.settings.clearRecentFiles();
        expect(env.settings.fileBookmark(folder.path), 'folder-bm');

        final queue = _queue(tester);
        final thirdIndex = queue.items.indexWhere(
          (source) => source.value == third,
        );
        final secondIndex = queue.items.indexWhere(
          (source) => source.value == second,
        );
        queue.removeAt(thirdIndex);
        queue.removeAt(secondIndex);
        expect(env.settings.fileBookmark(folder.path), isNull);
        report.pass('B2-7.3');
      },
    );

    testWidgets('B2-7.4 clearing Recents keeps bookmarks for the live queue', (
      tester,
    ) async {
      final first = _fileIn(Directory(p.join(_tempDir.path, 'rec-a')), 'a.mp3');
      final second = _fileIn(
        Directory(p.join(_tempDir.path, 'rec-b')),
        'b.mp3',
      );

      final env = await _mountBookmarkPlayer(tester);
      _seedExactBookmarks(env.settings, [first, second]);

      PlayerScreenHarness.filePickerPaths = [first, second];
      await _openPicked(tester);
      await _waitUntil(
        tester,
        () => _queue(tester).length == 2 && env.player.openCalls.isNotEmpty,
      );

      expect(env.settings.fileBookmark(second), _bookmarkFor(second));
      env.settings.clearRecentFiles();
      expect(env.settings.recentFiles, isEmpty);
      expect(env.settings.fileBookmark(second), _bookmarkFor(second));

      _queue(tester).clear();
      expect(env.settings.fileBookmark(second), isNull);
      report.pass('B2-7.4');
    });

    testWidgets('B2-7.5 removing the last covered item releases its bookmark', (
      tester,
    ) async {
      final first = _fileIn(
        Directory(p.join(_tempDir.path, 'remove-a')),
        'a.mp3',
      );
      final second = _fileIn(
        Directory(p.join(_tempDir.path, 'remove-b')),
        'b.mp3',
      );

      final env = await _mountBookmarkPlayer(tester);
      _seedExactBookmarks(env.settings, [first, second]);

      PlayerScreenHarness.filePickerPaths = [first, second];
      await _openPicked(tester);
      await _waitUntil(
        tester,
        () => _queue(tester).length == 2 && env.player.openCalls.isNotEmpty,
      );

      final queue = _queue(tester);
      final secondIndex = queue.items.indexWhere(
        (source) => source.value == second,
      );
      queue.removeAt(secondIndex);

      expect(env.settings.fileBookmark(second), isNull);
      expect(env.settings.fileBookmark(first), _bookmarkFor(first));
      report.pass('B2-7.5');
    });

    testWidgets('B2-7.6 a fully failed batch releases its bookmarks', (
      tester,
    ) async {
      final first = _fileIn(
        Directory(p.join(_tempDir.path, 'fail-a')),
        'a.mp3',
      );
      final second = _fileIn(
        Directory(p.join(_tempDir.path, 'fail-b')),
        'b.mp3',
      );

      final env = await _mountBookmarkPlayer(tester);
      _seedExactBookmarks(env.settings, [first, second]);
      env.player.failOpenPaths([first, second]);

      PlayerScreenHarness.filePickerPaths = [first, second];
      await _openPicked(tester);
      await _waitUntil(
        tester,
        () => env.player.openAttemptPaths.contains(second),
      );
      await _settle(tester);

      expect(_queue(tester).isEmpty, isTrue);
      expect(env.settings.recentFiles, isEmpty);
      expect(env.settings.fileBookmark(first), isNull);
      expect(env.settings.fileBookmark(second), isNull);
      report.pass('B2-7.6');
    });

    testWidgets('B2-7.7 disposal cancels pending bookmark retention', (
      tester,
    ) async {
      final first = _fileIn(
        Directory(p.join(_tempDir.path, 'cancel-a')),
        'a.mp3',
      );
      final second = _fileIn(
        Directory(p.join(_tempDir.path, 'cancel-b')),
        'b.mp3',
      );

      final env = await _mountBookmarkPlayer(tester);
      _seedExactBookmarks(env.settings, [first, second]);
      env.player.openDelay = const Duration(seconds: 2);

      PlayerScreenHarness.filePickerPaths = [first, second];
      await _pressOpen(tester);
      await _waitUntil(
        tester,
        () => env.player.openAttemptPaths.contains(first),
        step: const Duration(milliseconds: 10),
        rounds: 50,
      );
      expect(env.player.openAttemptPaths, contains(first));
      expect(env.settings.fileBookmark(second), _bookmarkFor(second));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 2500));
      await tester.pump();

      expect(env.settings.fileBookmark(first), isNull);
      expect(env.settings.fileBookmark(second), isNull);
      report.pass('B2-7.7');
    });

    testWidgets(
      'B2-7.8 opening B after A keeps the picker-time bookmark and reopens it',
      (tester) async {
        final first = _fileIn(
          Directory(p.join(_tempDir.path, 'single-a')),
          'a.mp3',
        );
        final second = _fileIn(
          Directory(p.join(_tempDir.path, 'single-b')),
          'b.mp3',
        );

        final env = await _mountBookmarkPlayer(tester);
        _seedExactBookmarks(env.settings, [first]);

        PlayerScreenHarness.filePickerPaths = [first];
        await _openPicked(tester);
        await _waitUntil(
          tester,
          () => env.player.openCalls.any((call) => call.path == first),
        );

        // A native picker captures B's bookmark when B is selected, after A
        // is already playing. Seed at that point so non-macOS runs, where
        // BookmarkService.capture is a no-op, still model the same sequence.
        _seedExactBookmarks(env.settings, [second]);
        PlayerScreenHarness.filePickerPaths = [second];
        await _openPicked(tester);
        await _waitUntil(
          tester,
          () => env.player.openCalls.any((call) => call.path == second),
        );

        expect(env.settings.fileBookmark(second), _bookmarkFor(second));
        expect(_queue(tester).items.map((source) => source.value), [second]);

        _resolvedBookmarks.clear();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        final reopened = HeadlessPlayerService();
        await tester.pumpWidget(
          PlayerScreenHarness.wrap(
            settings: env.settings,
            debugLog: env.debugLog,
            updates: env.updates,
            playerService: reopened,
            headlessMediaSurface: true,
            initialPendingLoad: PlayableSource.file(second),
          ),
        );
        await _settle(tester);
        await _waitUntil(
          tester,
          () => reopened.openCalls.any((call) => call.path == second),
        );

        expect(reopened.openCalls.map((call) => call.path), contains(second));
        expect(env.settings.fileBookmark(second), _bookmarkFor(second));
        if (Platform.isMacOS) {
          expect(_resolvedBookmarks, contains(_bookmarkFor(second)));
        }
        report.pass('B2-7.8');
      },
    );

    testWidgets(
      'B2-7.9 failed single load restores the queue and its bookmarks',
      (tester) async {
        final first = _fileIn(
          Directory(p.join(_tempDir.path, 'restore-a')),
          'a.mp3',
        );
        final second = _fileIn(
          Directory(p.join(_tempDir.path, 'restore-b')),
          'b.mp3',
        );
        final failing = _fileIn(
          Directory(p.join(_tempDir.path, 'restore-bad')),
          'bad.mp3',
        );

        final env = await _mountBookmarkPlayer(
          tester,
          initialLoadedSource: PlayableSource.file(first),
          initialPlaylistSources: [
            PlayableSource.file(first),
            PlayableSource.file(second),
          ],
        );
        _seedExactBookmarks(env.settings, [first, second, failing]);
        env.player
          ..openDelay = const Duration(seconds: 2)
          ..failOpenPaths([failing]);

        PlayerScreenHarness.filePickerPaths = [failing];
        await _pressOpen(tester);
        await _waitUntil(
          tester,
          () => env.player.openAttemptPaths.contains(failing),
          step: const Duration(milliseconds: 10),
          rounds: 50,
        );

        env.settings.clearRecentFiles();
        expect(env.settings.fileBookmark(first), _bookmarkFor(first));
        expect(env.settings.fileBookmark(second), _bookmarkFor(second));

        await tester.pump(const Duration(milliseconds: 2500));
        await _settle(tester);

        expect(_queue(tester).items.map((source) => source.value), [
          first,
          second,
        ]);
        expect(env.settings.fileBookmark(failing), isNull);
        expect(env.settings.fileBookmark(first), _bookmarkFor(first));
        expect(env.settings.fileBookmark(second), _bookmarkFor(second));
        report.pass('B2-7.9');
      },
    );

    test(
      'B2-7.10 a disposed load queue still releases pending retention',
      () async {
        final rig = await _queueRig();
        final path = _fileIn(
          Directory(p.join(_tempDir.path, 'queue-disposed')),
          'a.mp3',
        );
        rig.settings.setFileBookmark(path, _bookmarkFor(path));

        rig.playback.dispose();
        rig.coordinator.enqueue([path], playNow: true);
        await _drain(12);

        expect(rig.player.openAttemptPaths, isEmpty);
        expect(rig.settings.fileBookmark(path), isNull);
        report.pass('B2-7.10');
      },
    );
  });

  group('F8 stale metadata', () {
    test(
      'B2-8.1 duration refresh keeps tagged and untagged conventions',
      () async {
        final rig = await _mediaRig();
        final source = PlayableSource.file('/media/tagged.mp3');
        const duration = Duration(minutes: 2);
        rig.playback.beginLoad();
        rig.state.currentSource = source;
        rig.state.duration = duration;
        rig.state.isAudioFile = true;
        rig.player.metadata.addAll(const {
          'metadata/by-key/title': 'Tagged Title',
          'metadata/by-key/artist': 'Tagged Artist',
          'metadata/by-key/album': 'Tagged Album',
        });

        rig.media.onDuration(duration);
        await _waitForAsync(() => rig.session.updates.isNotEmpty);

        expect(rig.media.displayTitle, 'Tagged Title');
        expect(rig.media.displayArtist, 'Tagged Artist');
        expect(rig.media.displayAlbum, 'Tagged Album');
        expect(rig.session.updates, hasLength(1));
        final tagged = rig.session.updates.single;
        expect(tagged['title'], 'Tagged Title');
        expect(tagged['artist'], 'Tagged Artist');
        expect(tagged['album'], 'Tagged Album');
        expect(tagged['duration'], duration);
        expect(
          tagged['trackIdentity'],
          '${source.value}#${rig.playback.loadGeneration}',
        );
        expect(tagged['isAudio'], isTrue);

        final untagged = PlayableSource.file('/media/Untagged Song.mp3');
        rig.playback.beginLoad();
        rig.state.currentSource = untagged;
        rig.state.duration = const Duration(seconds: 30);
        rig.player.metadata.clear();
        rig.media.onDuration(const Duration(seconds: 30));
        await _waitForAsync(() => rig.session.updates.length == 2);

        expect(rig.media.displayTitle, 'Untagged Song');
        final untaggedUpdate = rig.session.updates.last;
        expect(untaggedUpdate['title'], 'Untagged Song.mp3');
        expect(untaggedUpdate['artist'], isNull);
        expect(untaggedUpdate['album'], isNull);
        expect(untaggedUpdate['duration'], const Duration(seconds: 30));
        report.pass('B2-8.1');
      },
    );

    test(
      'B2-8.2 delayed metadata never crosses into the next source',
      () async {
        final rig = await _mediaRig();
        final first = PlayableSource.file('/media/old.mp3');
        final second = PlayableSource.file('/media/new.mp3');
        final gate = Completer<void>();
        rig.player.metadataGate = gate;
        rig.player.metadata.addAll(const {
          'metadata/by-key/title': 'Old Title',
          'metadata/by-key/artist': 'Old Artist',
          'metadata/by-key/album': 'Old Album',
        });
        rig.playback.beginLoad();
        rig.state.currentSource = first;
        rig.state.duration = const Duration(minutes: 1);
        rig.state.isAudioFile = true;

        rig.media.onDuration(const Duration(minutes: 1));
        await _drain(3);
        expect(rig.player.metadataReads, greaterThan(0));

        rig.media.clearDisplayMetadata();
        rig.state.beginSourceLoad(second, 'mp3');
        rig.playback.beginLoad();
        rig.player.metadataGate = null;
        rig.player.metadata['metadata/by-key/title'] = 'New Title';
        gate.complete();
        await _drain();

        expect(rig.media.displayTitle, isNull);
        expect(rig.session.updates, isEmpty);
        report.pass('B2-8.2');
      },
    );

    test('B2-8.3 stop drops delayed metadata', () async {
      final rig = await _mediaRig();
      final source = PlayableSource.file('/media/stopped.mp3');
      final gate = Completer<void>();
      rig.player.metadataGate = gate;
      rig.player.metadata.addAll(const {
        'metadata/by-key/title': 'Stopped Title',
        'metadata/by-key/artist': 'Stopped Artist',
      });
      rig.playback.beginLoad();
      rig.state.currentSource = source;
      rig.state.duration = const Duration(minutes: 1);
      rig.state.isAudioFile = true;

      rig.media.onDuration(const Duration(minutes: 1));
      await _drain(3);
      expect(rig.player.metadataReads, greaterThan(0));

      rig.state.clearMediaSurface();
      rig.media.clearDisplayMetadata();
      rig.playback.beginLoad();
      gate.complete();
      await _drain();

      expect(rig.media.displayTitle, isNull);
      expect(rig.session.updates, isEmpty);
      report.pass('B2-8.3');
    });

    test('B2-8.4 disposal drops delayed metadata', () async {
      final rig = await _mediaRig();
      final source = PlayableSource.file('/media/disposed.mp3');
      final gate = Completer<void>();
      rig.player.metadataGate = gate;
      rig.player.metadata.addAll(const {
        'metadata/by-key/title': 'Disposed Title',
        'metadata/by-key/artist': 'Disposed Artist',
      });
      rig.playback.beginLoad();
      rig.state.currentSource = source;
      rig.state.duration = const Duration(minutes: 1);
      rig.state.isAudioFile = true;

      rig.media.onDuration(const Duration(minutes: 1));
      await _drain(3);
      expect(rig.player.metadataReads, greaterThan(0));

      rig.flags.disposed = true;
      gate.complete();
      await _drain();

      expect(rig.media.displayTitle, isNull);
      expect(rig.session.updates, isEmpty);
      report.pass('B2-8.4');
    });

    test('B2-8.5 delayed album art never reaches a newer source', () async {
      final rig = await _mediaRig();
      final first = PlayableSource.file('/media/art-old.mp3');
      final second = PlayableSource.file('/media/art-new.mp3');
      final gate = Completer<void>();
      rig.player.screenshotGate = gate;
      rig.state.hasAlbumArtTrack = true;
      rig.state.isAudioFile = true;
      rig.player.metadata['metadata/by-key/title'] = 'Old Art Title';
      rig.playback.beginLoad();
      rig.state.currentSource = first;
      rig.state.duration = const Duration(minutes: 1);
      rig.state.isAudioFile = true;

      unawaited(rig.media.refreshMetadata(first));
      await _waitForAsync(() => rig.media.displayTitle == 'Old Art Title');
      expect(rig.media.displayTitle, 'Old Art Title');

      rig.media.resetArtForNewLoad();
      rig.media.clearDisplayMetadata();
      rig.state.beginSourceLoad(second, 'mp3');
      rig.playback.beginLoad();
      rig.player.screenshotGate = null;
      gate.complete();
      await _drain();

      expect(rig.media.displayTitle, isNull);
      expect(rig.session.updates, isEmpty);
      report.pass('B2-8.5');
    });
  });
}
