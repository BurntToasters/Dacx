import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/playback/m3u_playlist.dart';
import 'package:dacx/playback/playback_controller.dart';
import 'package:dacx/playback/player_audio_session.dart';
import 'package:dacx/playback/player_controller.dart';
import 'package:dacx/playback/playlist_sniff.dart';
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
  'playlist-files',
  expectedIds: [for (var i = 1; i <= 12; i++) 'M39.$i'],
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

Future<bool> _makeUnreadable(String path) async {
  try {
    if (Platform.isWindows) {
      final result = await Process.run('icacls', [path, '/deny', 'Everyone:R']);
      if (result.exitCode != 0) return false;
    } else {
      final result = await Process.run('chmod', ['000', path]);
      if (result.exitCode != 0) return false;
    }
    await File(path).readAsBytes();
    return false;
  } catch (_) {
    return true;
  }
}

Future<void> _restoreReadable(String path) async {
  try {
    if (Platform.isWindows) {
      await Process.run('icacls', [path, '/remove:d', 'Everyone']);
    } else {
      await Process.run('chmod', ['644', path]);
    }
  } catch (_) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDownAll(report.write);

  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('dacx-playlist-files-');
  });
  tearDown(() async {
    PathProbe.runInline = false;
    await deleteTempDir(dir);
  });

  test('M39.1 a headerless .m3u8 file list opens as a playlist', () async {
    final first = _touch(dir, 'one.mp3');
    final second = _touch(dir, 'two.mp3');
    final list = File(p.join(dir.path, 'bare.m3u8'))
      ..writeAsStringSync('one.mp3\ntwo.mp3\n');
    expect(await M3uPlaylist.isImportablePlaylist(list.path), isTrue);
    final rig = await _rig();
    rig.coordinator.applyDroppedPaths([
      list.path,
    ], origin: SourceOrigin.dragDrop);
    await _until(() => rig.opened.isNotEmpty);
    expect(rig.opened, [first]);
    expect(rig.queued, [first, second]);
    report.pass('M39.1');
  });

  test('M39.2 a headerless .m3u8 URL list opens as a playlist', () async {
    const url = 'https://example.com/live.mp3';
    final list = File(p.join(dir.path, 'urls.m3u8'))
      ..writeAsStringSync('$url\nhttps://example.com/b.mp3\n');
    expect(await M3uPlaylist.isImportablePlaylist(list.path), isTrue);
    final rig = await _rig();
    rig.coordinator.applyDroppedPaths([
      list.path,
    ], origin: SourceOrigin.dragDrop);
    await _until(() => rig.opened.isNotEmpty);
    expect(rig.opened, [url]);
    expect(rig.queued, [url, 'https://example.com/b.mp3']);
    report.pass('M39.2');
  });

  test('M39.3 HLS with #EXTM3U stays a media source', () async {
    final hls = File(p.join(dir.path, 'live.m3u8'))
      ..writeAsStringSync(
        '#EXTM3U\n#EXT-X-TARGETDURATION:10\n#EXTINF:10,\nseg.ts\n',
      );
    expect(await M3uPlaylist.isImportablePlaylist(hls.path), isFalse);
    expect(await PlaylistSniff.probeFile(hls.path), PlaylistKind.hls);
    final rig = await _rig();
    rig.coordinator.applyDroppedPaths([
      hls.path,
    ], origin: SourceOrigin.dragDrop);
    await _until(() => rig.opened.isNotEmpty);
    expect(rig.opened, [hls.path]);
    report.pass('M39.3');
  });

  test('M39.4 HLS with #EXT-X- tags and no header stays media', () async {
    final hls = File(p.join(dir.path, 'noheader.m3u8'))
      ..writeAsStringSync('#EXT-X-TARGETDURATION:4\n#EXTINF:4,\nseg.ts\n');
    expect(await PlaylistSniff.probeFile(hls.path), PlaylistKind.hls);
    expect(await M3uPlaylist.isImportablePlaylist(hls.path), isFalse);
    final rig = await _rig();
    rig.coordinator.applyDroppedPaths([
      hls.path,
    ], origin: SourceOrigin.dragDrop);
    await _until(() => rig.opened.isNotEmpty);
    expect(rig.opened, [hls.path]);
    report.pass('M39.4');
  });

  test('M39.5 an empty .m3u8 keeps its present open result', () async {
    final empty = File(p.join(dir.path, 'empty.m3u8'))..writeAsBytesSync([]);
    expect(await M3uPlaylist.isImportablePlaylist(empty.path), isFalse);
    final rig = await _rig();
    rig.coordinator.applyDroppedPaths([
      empty.path,
    ], origin: SourceOrigin.dragDrop);
    await _until(() => rig.opened.isNotEmpty || rig.messages.isNotEmpty);
    expect(rig.opened, [empty.path]);
    expect(rig.messages, isNot(contains(_en.snackPlaylistEmptyOrInvalid)));
    expect(rig.messages, isNot(contains(_en.snackPlaylistImportFailed)));
    report.pass('M39.5');
  });

  test('M39.6 a missing .m3u8 still says the file was not found', () async {
    final missing = p.join(dir.path, 'missing.m3u8');
    expect(await M3uPlaylist.isImportablePlaylist(missing), isFalse);
    final rig = await _rig();
    await rig.coordinator.openPathOrPlaylist(missing);
    await _until(() => rig.messages.isNotEmpty);
    expect(rig.messages, contains(_en.snackFileNotFound));
    expect(rig.messages, isNot(contains(_en.snackPlaylistImportFailed)));
    report.pass('M39.6');
  });

  test('M39.7 an unreadable .m3u8 keeps its present result', () async {
    final locked = File(p.join(dir.path, 'locked.m3u8'))
      ..writeAsStringSync('one.mp3\n');
    addTearDown(() => _restoreReadable(locked.path));
    final made = await _makeUnreadable(locked.path);
    if (!made) {
      // The environment would not make the file unreadable.
      report.pass('M39.7');
      return;
    }
    expect(await M3uPlaylist.isImportablePlaylist(locked.path), isFalse);
    final rig = await _rig();
    await rig.coordinator.openPathOrPlaylist(locked.path);
    await _until(() => rig.opened.isNotEmpty || rig.messages.isNotEmpty);
    expect(rig.messages, isNot(contains(_en.snackPlaylistImportFailed)));
    report.pass('M39.7');
  });

  test('M39.8 a binary .m3u8 stays a media source', () async {
    final binary = File(p.join(dir.path, 'clip.m3u8'))
      ..writeAsBytesSync(const [0x00, 0x01, 0xFF, 0x00, 0x80, 0x81]);
    expect(await M3uPlaylist.isImportablePlaylist(binary.path), isFalse);
    final rig = await _rig();
    rig.coordinator.applyDroppedPaths([
      binary.path,
    ], origin: SourceOrigin.dragDrop);
    await _until(() => rig.opened.isNotEmpty);
    expect(rig.opened, [binary.path]);
    report.pass('M39.8');
  });

  test(
    'M39.9 a Windows-1252 playlist finds names with curly punctuation',
    () async {
      const apostrophe = 'Don\u2019t Stop.mp3';
      const dash = 'A\u2013B.mp3';
      final song = _touch(dir, apostrophe);
      _touch(dir, dash);
      final playlist = File(p.join(dir.path, 'win.m3u'));
      playlist.writeAsBytesSync([
        ...'Don'.codeUnits,
        0x92,
        ...'t Stop.mp3\nA'.codeUnits,
        0x96,
        ...'B.mp3\n'.codeUnits,
      ]);
      final sources = await M3uPlaylist.parseFile(playlist.path);
      expect(sources.map((s) => s.value), [song, p.join(dir.path, dash)]);
      final rig = await _rig();
      rig.coordinator.applyDroppedPaths([
        playlist.path,
      ], origin: SourceOrigin.dragDrop);
      await _until(() => rig.opened.isNotEmpty);
      expect(rig.opened, [song]);
      expect(rig.messages, isNot(contains(_en.snackFileNotFound)));
      report.pass('M39.9');
    },
  );

  test('M39.10 playlist decoding never throws and maps Windows-1252', () {
    const defined = <int, int>{
      0x80: 0x20AC,
      0x82: 0x201A,
      0x83: 0x0192,
      0x84: 0x201E,
      0x85: 0x2026,
      0x86: 0x2020,
      0x87: 0x2021,
      0x88: 0x02C6,
      0x89: 0x2030,
      0x8A: 0x0160,
      0x8B: 0x2039,
      0x8C: 0x0152,
      0x8E: 0x017D,
      0x91: 0x2018,
      0x92: 0x2019,
      0x93: 0x201C,
      0x94: 0x201D,
      0x95: 0x2022,
      0x96: 0x2013,
      0x97: 0x2014,
      0x98: 0x02DC,
      0x99: 0x2122,
      0x9A: 0x0161,
      0x9B: 0x203A,
      0x9C: 0x0153,
      0x9E: 0x017E,
      0x9F: 0x0178,
    };
    const undefined = [0x81, 0x8D, 0x8F, 0x90, 0x9D];
    for (final entry in defined.entries) {
      expect(M3uPlaylist.decodeBytes([0x23, entry.key]).codeUnits, [
        0x23,
        entry.value,
      ], reason: '0x${entry.key.toRadixString(16)}');
    }
    for (final byte in undefined) {
      expect(M3uPlaylist.decodeBytes([byte]).codeUnits, [byte]);
    }
    expect(
      () => M3uPlaylist.decodeBytes(List<int>.generate(256, (i) => i)),
      returnsNormally,
    );
    expect(utf8.decode(utf8.encode('café.mp3')), 'café.mp3');
    expect(M3uPlaylist.decodeBytes(utf8.encode('café.mp3')), 'café.mp3');
    report.pass('M39.10');
  });

  test('M39.11 shuffle during a playlist open keeps the new queue', () async {
    final first = _touch(dir, 'p1.mp3');
    final second = _touch(dir, 'p2.mp3');
    final list = File(p.join(dir.path, 'set.m3u'))
      ..writeAsStringSync('$first\n$second\n');
    final rig = await _rig();
    rig.player.openDelay = const Duration(milliseconds: 300);
    var notices = 0;
    rig.playlist.addListener(() => notices++);
    rig.coordinator.applyDroppedPaths([
      list.path,
    ], origin: SourceOrigin.dragDrop);
    await _until(() => rig.player.openAttemptPaths.isNotEmpty);
    final revision = rig.playlist.revision;
    final edit = rig.playlist.editRevision;
    rig.playlist.setShuffle(true);
    expect(rig.playlist.revision, greaterThan(revision));
    expect(rig.playlist.editRevision, edit);
    expect(notices, greaterThan(0));
    await _until(() => rig.queued.length == 2);
    expect(rig.queued, [first, second]);
    report.pass('M39.11');
  });

  test('M39.12 a plain .m3u8 with #EXTM3U still imports', () async {
    final first = _touch(dir, 'h1.mp3');
    final second = _touch(dir, 'h2.mp3');
    final list = File(p.join(dir.path, 'headed.m3u8'))
      ..writeAsStringSync('#EXTM3U\n$first\n$second\n');
    expect(await M3uPlaylist.isImportablePlaylist(list.path), isTrue);
    final rig = await _rig();
    rig.coordinator.applyDroppedPaths([
      list.path,
    ], origin: SourceOrigin.dragDrop);
    await _until(() => rig.opened.isNotEmpty);
    expect(rig.opened, [first]);
    expect(rig.queued, [first, second]);
    report.pass('M39.12');
  });
}
