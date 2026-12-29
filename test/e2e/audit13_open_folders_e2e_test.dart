import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/playback/media_folder_scanner.dart';
import 'package:dacx/playback/playback_controller.dart';
import 'package:dacx/playback/player_audio_session.dart';
import 'package:dacx/playback/player_controller.dart';
import 'package:dacx/playback/player_path_utils.dart';
import 'package:dacx/playback/source_load_validation_policy.dart';
import 'package:dacx/screens/player/media_session_coordinator.dart';
import 'package:dacx/screens/player/player_file_pickers.dart';
import 'package:dacx/screens/player/source_load_coordinator.dart';
import 'package:dacx/screens/player/track_chapter_controller.dart';
import 'package:dacx/services/advanced_playback_controller.dart';
import 'package:dacx/services/debug_log_service.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/idle_inhibit_service.dart';
import 'package:dacx/services/media_session_service.dart';
import 'package:dacx/services/path_probe.dart';
import 'package:dacx/services/playlist_service.dart';
import 'package:dacx/services/seek_preview_service.dart';

import '../support/audit13_report.dart';
import '../support/player_screen_harness.dart';
import '../support/temp_dir_cleanup.dart';

final report = Audit13Report(
  'open-folders',
  expectedIds: [for (var i = 1; i <= 15; i++) 'M38.$i'],
);

final _en = lookupAppLocalizations(const Locale('en'));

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

class _Rig {
  _Rig(this.coordinator, this.player, this.playlist, this.messages);

  final SourceLoadCoordinator coordinator;
  final HeadlessPlayerService player;
  final PlaylistService playlist;
  final List<String> messages;

  List<String> get opened =>
      player.openCalls.map((c) => c.path).toList(growable: false);

  List<String> get queued =>
      playlist.items.map((item) => item.value).toList(growable: false);
}

Future<_Rig> _rig({bool headless = false}) async {
  PathProbe.runInline = true;
  final services = await PlayerScreenHarness.createServices();
  addTearDown(services.settings.dispose);
  final player = HeadlessPlayerService();
  addTearDown(player.dispose);
  final playback = PlaybackController();
  addTearDown(playback.dispose);
  final playerState = PlayerController();
  final playlist = PlaylistService();
  addTearDown(playlist.dispose);
  final seekPreview = SeekPreviewService();
  addTearDown(seekPreview.dispose);
  final media = MediaSessionCoordinator(
    settings: services.settings,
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
    settings: services.settings,
    player: player,
  );
  addTearDown(advanced.dispose);
  final pickers = PlayerFilePickers(
    settings: services.settings,
    restoreFocus: () {},
  );
  final tracks = TrackChapterController(
    settings: services.settings,
    playerService: player,
    audioSession: PlayerAudioSession(
      playerService: player,
      settings: services.settings,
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
    settings: services.settings,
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
  addTearDown(coordinator.dispose);
  return _Rig(coordinator, player, playlist, messages);
}

Future<void> _until(bool Function() done, {int rounds = 200}) async {
  for (var i = 0; i < rounds && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

String _touch(Directory dir, String name) {
  final file = File(p.join(dir.path, name));
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(const [0]);
  return file.path;
}

List<String> _names(Iterable<String> paths) =>
    [for (final path in paths) p.basename(path)]..sort();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(report.write);

  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('dacx-open-folders-');
  });
  tearDown(() async {
    PathProbe.holdForTesting = null;
    PathProbe.runInline = false;
    await deleteTempDir(dir);
  });

  test('M38.1 folder scan leaves out ._* sidecar files', () async {
    _touch(dir, 'Song.mp3');
    _touch(dir, '._Song.mp3');
    final result = await MediaFolderScanner.scan(dir.path);
    expect(_names(result.paths), ['Song.mp3']);
    report.pass('M38.1');
  });

  test('M38.2 trash folders under the opened folder are left out', () async {
    _touch(dir, 'keep.mp3');
    _touch(dir, p.join('.Trashes', 'gone.mp3'));
    _touch(dir, p.join('.Trash', 'old.mp3'));
    _touch(dir, p.join('.Trash-1000', 'linux.mp3'));
    _touch(dir, p.join(r'$RECYCLE.BIN', 'win.mp3'));
    _touch(dir, p.join('.trashes', 'case.mp3'));
    _touch(dir, p.join(r'$Recycle.Bin', 'case-win.mp3'));
    final result = await MediaFolderScanner.scan(dir.path);
    expect(_names(result.paths), ['keep.mp3']);
    report.pass('M38.2');
  });

  test('M38.3 opening a trash folder itself still queues its media', () async {
    final trash = Directory(p.join(dir.path, '.Trashes'))..createSync();
    _touch(trash, 'inside.mp3');
    _touch(trash, p.join('nested', 'deep.mp3'));
    final result = await MediaFolderScanner.scan(trash.path);
    expect(_names(result.paths), ['deep.mp3', 'inside.mp3']);
    report.pass('M38.3');
  });

  test('M38.4 other dot-names stay in the scan', () async {
    _touch(dir, '.hidden.mp3');
    _touch(dir, 'plain.mp3');
    final result = await MediaFolderScanner.scan(dir.path);
    expect(_names(result.paths), ['.hidden.mp3', 'plain.mp3']);
    report.pass('M38.4');
  });

  test(
    'M38.5 sidecars and trash contents are not counted as skipped',
    () async {
      _touch(dir, 'keep.mp3');
      _touch(dir, '._keep.mp3');
      _touch(dir, p.join('.Trashes', 'gone.mp3'));
      File(p.join(dir.path, 'notes.txt')).writeAsStringSync('skip');
      final result = await MediaFolderScanner.scan(dir.path);
      expect(_names(result.paths), ['keep.mp3']);
      expect(result.skipped, 1);
      report.pass('M38.5');
    },
  );

  test('M38.6 a folder does not queue a plain-playlist .m3u8', () async {
    final song = _touch(dir, 'song.mp3');
    File(p.join(dir.path, 'list.m3u8')).writeAsStringSync('#EXTM3U\n$song\n');
    File(p.join(dir.path, 'bare.m3u8')).writeAsStringSync('song.mp3\n');
    final result = await MediaFolderScanner.scan(dir.path);
    expect(_names(result.paths), ['song.mp3']);
    report.pass('M38.6');
  });

  test('M38.7 an HLS .m3u8 inside a folder stays queued', () async {
    _touch(dir, 'song.mp3');
    File(p.join(dir.path, 'live.m3u8')).writeAsStringSync(
      '#EXTM3U\n#EXT-X-TARGETDURATION:10\n#EXTINF:10,\nseg.ts\n',
    );
    File(p.join(dir.path, 'bare-hls.m3u8'))
        .writeAsStringSync('#EXT-X-TARGETDURATION:4\n#EXTINF:4,\nseg.ts\n');
    final result = await MediaFolderScanner.scan(dir.path);
    expect(_names(result.paths), ['bare-hls.m3u8', 'live.m3u8', 'song.mp3']);
    report.pass('M38.7');
  });

  test('M38.8 shuffle during a folder open keeps the new queue', () async {
    final song = _touch(dir, 'a.mp3');
    _touch(dir, 'b.mp3');
    final rig = await _rig();
    rig.player.openDelay = const Duration(milliseconds: 300);
    var notices = 0;
    rig.playlist.addListener(() => notices++);
    rig.coordinator.applyDroppedPaths([
      dir.path,
    ], origin: SourceOrigin.dragDrop);
    await _until(() => rig.player.openAttemptPaths.isNotEmpty);
    final revision = rig.playlist.revision;
    final edit = rig.playlist.editRevision;
    rig.playlist.setShuffle(true);
    expect(rig.playlist.shuffle, isTrue);
    expect(rig.playlist.revision, greaterThan(revision));
    expect(rig.playlist.editRevision, edit);
    expect(notices, greaterThan(0));
    await _until(() => rig.opened.contains(song) && rig.queued.length == 2);
    expect(rig.queued, hasLength(2));
    expect(rig.opened, isNotEmpty);
    report.pass('M38.8');
  });

  test('M38.9 a command-line folder opens like a dropped folder', () async {
    final song = _touch(dir, 'cli.mp3');
    final rig = await _rig();
    await rig.coordinator.openRequestedFileRequest(
      OpenFileRequest(path: dir.path),
      origin: SourceOrigin.forwarded,
    );
    await _until(() => rig.opened.isNotEmpty);
    expect(rig.opened, [song]);
    expect(rig.messages, isNot(contains(_en.snackFileNotFound)));
    report.pass('M38.9');
  });

  test('M38.10 unsafe folder paths from Open With stay refused', () async {
    final rig = await _rig();
    const unc = r'\\server\share\album';
    await rig.coordinator.openRequestedFileRequest(
      const OpenFileRequest(path: unc),
      origin: SourceOrigin.forwarded,
    );
    expect(rig.opened, isEmpty);
    expect(rig.messages, contains(_en.snackInvalidFilePath));
    expect(
      PlayerPathUtils.isUnsafeOpenPath(
        unc,
        allowUnc: SourceOrigin.forwarded.allowsUnc,
      ),
      isTrue,
    );
    rig.messages.clear();
    await rig.coordinator.openRequestedFileRequest(
      const OpenFileRequest(path: 'lavfi://sine'),
      origin: SourceOrigin.commandLine,
    );
    expect(rig.opened, isEmpty);
    expect(rig.messages, contains(_en.snackInvalidFilePath));
    report.pass('M38.10');
  });

  test(
    'M38.11 a dropped folder without media uses the folder message',
    () async {
      File(p.join(dir.path, 'notes.txt')).writeAsStringSync('x');
      final rig = await _rig();
      rig.coordinator.applyDroppedPaths([
        dir.path,
      ], origin: SourceOrigin.dragDrop);
      await _until(() => rig.messages.isNotEmpty);
      expect(rig.messages, [_en.snackNoSupportedMediaInFolder]);
      expect(rig.messages, isNot(contains(_en.snackPlaylistEmptyOrInvalid)));
      report.pass('M38.11');
    },
  );

  test('M38.12 a scan replaced by a newer drop stays silent', () async {
    final folderA = Directory(p.join(dir.path, 'a'))..createSync();
    final folderB = Directory(p.join(dir.path, 'b'))..createSync();
    for (var i = 0; i < 80; i++) {
      _touch(folderA, 'a$i.mp3');
    }
    final bSong = _touch(folderB, 'b.mp3');
    final rig = await _rig();
    rig.coordinator.applyDroppedPaths([
      folderA.path,
    ], origin: SourceOrigin.dragDrop);
    rig.coordinator.applyDroppedPaths([
      folderB.path,
    ], origin: SourceOrigin.dragDrop);
    await _until(() => rig.opened.contains(bSong));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(rig.opened, [bSong]);
    expect(rig.messages, isEmpty);
    report.pass('M38.12');
  });

  test('M38.13 one missing dropped file gives one message', () async {
    final missing = p.join(dir.path, 'gone.mp3');
    final rig = await _rig();
    rig.coordinator.applyDroppedPaths([missing], origin: SourceOrigin.dragDrop);
    await _until(() => rig.messages.isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(rig.messages, hasLength(1));
    expect(rig.messages.single, _en.snackDropPathInaccessible);
    report.pass('M38.13');
  });

  test(
    'M38.14 a folder cut at the item limit reports the truncation',
    () async {
      for (var i = 0; i < PlaylistService.maxQueueItems + 3; i++) {
        _touch(dir, 't$i.mp3');
      }
      final rig = await _rig();
      rig.coordinator.applyDroppedPaths([
        dir.path,
      ], origin: SourceOrigin.dragDrop);
      await _until(
        () =>
            rig.queued.length == PlaylistService.maxQueueItems &&
            rig.messages.isNotEmpty,
        rounds: 400,
      );
      expect(rig.queued, hasLength(PlaylistService.maxQueueItems));
      expect(
        rig.messages,
        contains(_en.snackQueueTruncated(PlaylistService.maxQueueItems, 3)),
      );
      report.pass('M38.14');
    },
  );

  test('M38.15 folder drop messages are not shown twice', () async {
    File(p.join(dir.path, 'notes.txt')).writeAsStringSync('x');
    final rig = await _rig();
    rig.coordinator.applyDroppedPaths([
      dir.path,
    ], origin: SourceOrigin.dragDrop);
    await _until(() => rig.messages.isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(
      rig.messages.where((m) => m == _en.snackNoSupportedMediaInFolder),
      hasLength(1),
    );
    report.pass('M38.15');
  });
}
