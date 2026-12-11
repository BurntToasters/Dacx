import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/playback/playback_controller.dart';
import 'package:dacx/playback/player_audio_session.dart';
import 'package:dacx/playback/player_controller.dart';
import 'package:dacx/screens/player/media_session_coordinator.dart';
import 'package:dacx/screens/player/player_file_pickers.dart';
import 'package:dacx/screens/player/source_load_coordinator.dart';
import 'package:dacx/screens/player/track_chapter_controller.dart';
import 'package:dacx/services/advanced_playback_controller.dart';
import 'package:dacx/services/debug_log_service.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/idle_inhibit_service.dart';
import 'package:dacx/services/media_session_service.dart';
import 'package:dacx/services/playlist_service.dart';
import 'package:dacx/services/seek_preview_service.dart';
import 'package:dacx/services/settings_service.dart';

import 'player_screen_harness.dart';

/// A detached source coordinator wired to real queue/settings objects and a
/// deterministic headless player. Widgets are not mounted, so tests can drive
/// queue races without fighting the screen lifecycle.
class SourceAuditRig {
  SourceAuditRig({
    required this.settings,
    required this.player,
    required this.playback,
    required this.playlist,
    required this.state,
    required this.coordinator,
  });

  final SettingsService settings;
  final GatedHeadlessPlayer player;
  final PlaybackController playback;
  final PlaylistService playlist;
  final PlayerController state;
  final SourceLoadCoordinator coordinator;
}

/// Headless player whose opens can be held open so a queue edit lands while
/// the coordinator is awaiting the source.
final class GatedHeadlessPlayer extends HeadlessPlayerService {
  Completer<void>? openStarted;
  Completer<void>? release;

  void holdOpen() {
    openStarted = Completer<void>();
    release = Completer<void>();
  }

  void releaseOpen() {
    final gate = release;
    if (gate != null && !gate.isCompleted) gate.complete();
  }

  @override
  Future<void> open(
    String filePath, {
    bool play = true,
    bool allowUnc = false,
  }) async {
    final started = openStarted;
    if (started != null && !started.isCompleted) started.complete();
    final gate = release;
    if (gate != null) await gate.future;
    await super.open(filePath, play: play, allowUnc: allowUnc);
  }
}

Future<SourceAuditRig> createSourceAuditRig({bool headlessMedia = true}) async {
  final services = await PlayerScreenHarness.createServices();
  addTearDown(services.settings.dispose);
  final settings = services.settings;
  final player = GatedHeadlessPlayer();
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
    isHeadlessMedia: () => headlessMedia,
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
  return SourceAuditRig(
    settings: settings,
    player: player,
    playback: playback,
    playlist: playlist,
    state: state,
    coordinator: coordinator,
  );
}

/// Deterministic native bookmark channel. `resolveAndStart` returns a copy of
/// [resolved] for a bookmark; a missing entry models a stale or denied
/// bookmark. Tokens are recorded on `stop`, never exposed to queue callers.
final class BookmarkChannelMock {
  final Map<String, Map<String, Object?>> resolved =
      <String, Map<String, Object?>>{};
  final List<MethodCall> calls = <MethodCall>[];
  final List<String> stoppedTokens = <String>[];

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PlayerScreenHarness.bookmarkChannel, (
          call,
        ) async {
          calls.add(call);
          final args = call.arguments;
          switch (call.method) {
            case 'create':
              final path = args is Map ? args['path'] as String? : null;
              return path == null || path.isEmpty ? null : 'bm:$path';
            case 'resolveAndStart':
              final bookmark = args is Map ? args['bookmark'] as String? : null;
              final hit = bookmark == null ? null : resolved[bookmark];
              return hit == null ? null : Map<String, Object?>.of(hit);
            case 'stop':
              final token = args is Map ? args['token'] as String? : null;
              if (token != null && token.isNotEmpty) {
                stoppedTokens.add(token);
              }
              return null;
          }
          return null;
        });
  }

  void addResolution({
    required String bookmark,
    required String path,
    required String token,
    bool stale = false,
    String? refreshed,
  }) {
    resolved[bookmark] = <String, Object?>{
      'path': path,
      'token': token,
      'stale': stale,
      'refreshed': ?refreshed,
    };
  }
}

String touchSource(Directory dir, String relative) {
  final file = File(p.join(dir.path, relative));
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(const <int>[]);
  return file.path;
}

/// Lets queued futures and real timers run without depending on wall-clock
/// sleeps in a widget test binding.
Future<void> drainSourceQueue([int rounds = 32]) async {
  for (var i = 0; i < rounds; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Future<void> waitForSource(bool Function() done, {int rounds = 800}) async {
  for (var i = 0; i < rounds && !done(); i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Future<void> waitForQueueIdle(SourceAuditRig rig) =>
    waitForSource(() => !rig.playback.loadQueue.isBusy);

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
