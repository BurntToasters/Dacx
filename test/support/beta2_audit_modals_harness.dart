import 'dart:async';

import 'package:media_kit/media_kit.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/models/chapter_info.dart';
import 'package:dacx/models/playable_source.dart';
import 'package:dacx/playback/playback_controller.dart';
import 'package:dacx/playback/player_audio_session.dart';
import 'package:dacx/playback/player_controller.dart';
import 'package:dacx/screens/player/player_file_pickers.dart';
import 'package:dacx/screens/player/track_chapter_controller.dart';
import 'package:dacx/services/debug_log_service.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/settings_service.dart';

const beta2AudioMain = AudioTrack('1', 'English', 'en');
const beta2AudioCommentary = AudioTrack('2', 'Commentary', 'en');
const beta2SubtitleEnglish = SubtitleTrack('1', 'English', 'en');
const beta2SubtitleFrench = SubtitleTrack('2', 'French', 'fr');

/// The settings route asks the platform for the installed version while it
/// builds (`UpdateService.currentVersionFromPlatform`). Plugin registrations
/// do not exist under `flutter test`, so the call must be answered here:
/// otherwise it fails with `MissingPluginException`, which becomes an
/// unhandled async error whenever no `FutureBuilder` subscribes (for example
/// when the about tile is below the viewport).
const beta2PackageInfoChannel = MethodChannel(
  'dev.fluttercommunity.plus/package_info',
);

/// Answers the package-info channel reached by the player and settings routes
/// exercised by the audit-modals E2E test with deterministic values.
void installBeta2AuditModalsPlatformMocks() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(beta2PackageInfoChannel, (call) async {
        if (call.method != 'getAll') return null;
        return <String, Object?>{
          'appName': 'Dacx',
          'packageName': 'run.rosie.dacx',
          'version': '1.1.0',
          'buildNumber': '1',
          'buildSignature': '',
        };
      });
}

void uninstallBeta2AuditModalsPlatformMocks() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(beta2PackageInfoChannel, null);
}

const _chaptersA = <ChapterInfo>[
  ChapterInfo(index: 0, title: 'A intro', time: Duration.zero),
  ChapterInfo(index: 1, title: 'A chapter', time: Duration(seconds: 30)),
];

const _chaptersB = <ChapterInfo>[
  ChapterInfo(index: 0, title: 'B intro', time: Duration.zero),
];

Tracks beta2TracksA() => Tracks(
  audio: [
    AudioTrack.auto(),
    AudioTrack.no(),
    beta2AudioMain,
    beta2AudioCommentary,
  ],
  video: const [],
  subtitle: [
    SubtitleTrack.auto(),
    SubtitleTrack.no(),
    beta2SubtitleEnglish,
    beta2SubtitleFrench,
  ],
);

Tracks _tracksB() => const Tracks(
  audio: [AudioTrack('9', 'B English', 'en')],
  video: [],
  subtitle: [SubtitleTrack('9', 'B English', 'en')],
);

/// A player service whose `lavfi-complex` clear can be held open so a test
/// can advance the playback generation inside `_disableMix`'s await.
class Beta2GatedPlayerService extends HeadlessPlayerService {
  String? gatedProperty;
  Completer<void>? propertyStarted;
  Completer<void>? propertyGate;

  Completer<void>? externalAudioStarted;
  Completer<void>? externalAudioGate;
  Completer<void>? externalSubtitleStarted;
  Completer<void>? externalSubtitleGate;

  @override
  Future<bool> setProperty(String name, String value) async {
    if (name == gatedProperty) {
      final started = propertyStarted;
      if (started != null && !started.isCompleted) started.complete();
      final gate = propertyGate;
      if (gate != null) await gate.future;
    }
    return super.setProperty(name, value);
  }

  @override
  Future<bool> addExternalAudio(String path, {bool allowUnc = false}) async {
    final started = externalAudioStarted;
    if (started != null && !started.isCompleted) started.complete();
    final gate = externalAudioGate;
    if (gate != null) await gate.future;
    return super.addExternalAudio(path, allowUnc: allowUnc);
  }

  @override
  Future<bool> addExternalSubtitle(String path, {bool allowUnc = false}) async {
    final started = externalSubtitleStarted;
    if (started != null && !started.isCompleted) started.complete();
    final gate = externalSubtitleGate;
    if (gate != null) await gate.future;
    return super.addExternalSubtitle(path, allowUnc: allowUnc);
  }
}

/// Deterministic external-file picker with optional gates.
class Beta2FakePickers extends PlayerFilePickers {
  Beta2FakePickers({required super.settings}) : super(restoreFocus: () {});

  String? audioPath;
  String? subtitlePath;
  Completer<void>? audioStarted;
  Completer<void>? audioGate;
  Completer<void>? subtitleStarted;
  Completer<void>? subtitleGate;

  @override
  Future<String?> pickExternalAudioFile() async {
    final started = audioStarted;
    if (started != null && !started.isCompleted) started.complete();
    final gate = audioGate;
    if (gate != null) await gate.future;
    return audioPath;
  }

  @override
  Future<String?> pickExternalSubtitleFile() async {
    final started = subtitleStarted;
    if (started != null && !started.isCompleted) started.complete();
    final gate = subtitleGate;
    if (gate != null) await gate.future;
    return subtitlePath;
  }
}

class Beta2TrackSelectionHarness {
  Beta2TrackSelectionHarness._({
    required this.settings,
    required this.player,
    required this.playback,
    required this.state,
    required this.pickers,
    required this.controller,
    required this.osdMessages,
    required this.messages,
    required this.bookmarks,
    required this.reloads,
    required this._flags,
  });

  static Future<Beta2TrackSelectionHarness> create() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsService(prefs);
    final player = Beta2GatedPlayerService();
    final playback = PlaybackController();
    final state = PlayerController();
    final pickers = Beta2FakePickers(settings: settings);
    final osdMessages = <String>[];
    final messages = <String>[];
    final bookmarks = <String>[];
    final reloads = <PlayableSource>[];
    final flags = _Flags();

    late final Beta2TrackSelectionHarness harness;
    final controller = TrackChapterController(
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
      log: (
        String event, {
        String? message,
        Map<String, Object?> Function()? detailsBuilder,
        DebugSeverity severity = DebugSeverity.info,
      }) {},
      isMounted: () => flags.mounted,
      isDisposed: () => flags.disposed,
      update: (fn) => fn(),
      l10n: () => lookupAppLocalizations(const Locale('en')),
      showOsd: osdMessages.add,
      showMessage: messages.add,
      syncIdleInhibit: () {},
      captureBookmark: (path) async {
        final started = harness.captureBookmarkStarted;
        if (started != null && !started.isCompleted) started.complete();
        final gate = harness.captureBookmarkGate;
        if (gate != null) await gate.future;
        bookmarks.add(path);
      },
      reloadSourceForMixChange: (source) async {
        reloads.add(source);
        if (harness.reloadCreatesGeneration) {
          playback.beginLoad();
          state.currentSource = PlayableSource.file(source.value);
        }
        final started = harness.reloadStarted;
        if (started != null && !started.isCompleted) started.complete();
        final gate = harness.reloadGate;
        if (gate != null) await gate.future;
      },
      refreshMetadata: (_) async {},
    );
    harness = Beta2TrackSelectionHarness._(
      settings: settings,
      player: player,
      playback: playback,
      state: state,
      pickers: pickers,
      controller: controller,
      osdMessages: osdMessages,
      messages: messages,
      bookmarks: bookmarks,
      reloads: reloads,
      flags: flags,
    );
    harness.setSourceA();
    return harness;
  }

  final SettingsService settings;
  final Beta2GatedPlayerService player;
  final PlaybackController playback;
  final PlayerController state;
  final Beta2FakePickers pickers;
  final TrackChapterController controller;
  final List<String> osdMessages;
  final List<String> messages;
  final List<String> bookmarks;
  final List<PlayableSource> reloads;
  final _Flags _flags;

  Completer<void>? captureBookmarkStarted;
  Completer<void>? captureBookmarkGate;
  bool reloadCreatesGeneration = false;
  Completer<void>? reloadStarted;
  Completer<void>? reloadGate;

  bool get mounted => _flags.mounted;
  set mounted(bool value) => _flags.mounted = value;

  bool get disposed => _flags.disposed;
  set disposed(bool value) => _flags.disposed = value;

  void setSourceA() {
    final tracks = beta2TracksA();
    state.currentSource = PlayableSource.file('/media/a.mkv');
    state.currentTracks = tracks;
    state.currentTrackSelection = const Track(
      audio: beta2AudioMain,
      subtitle: beta2SubtitleEnglish,
    );
    state.chapters = _chaptersA;
    state.subtitlesVisible = true;
    state.mixActive = false;
    player.emitTracks(tracks);
  }

  /// Simulates a same-path reopen starting while another load is in flight.
  void beginSameFileReopen() {
    playback.beginLoad();
    state.currentSource = PlayableSource.file('/media/a.mkv');
  }

  /// Simulates playlist auto-advance while a picker is open.
  void advanceToB() {
    playback.beginLoad();
    final tracks = _tracksB();
    state.currentSource = PlayableSource.file('/media/b.mkv');
    state.currentTracks = tracks;
    state.currentTrackSelection = const Track(
      audio: AudioTrack('9', 'B English', 'en'),
      subtitle: SubtitleTrack('9', 'B English', 'en'),
    );
    state.chapters = _chaptersB;
    player.emitTracks(tracks);
  }

  void dispose() {
    unawaited(player.dispose());
    state.dispose();
    playback.dispose();
    settings.dispose();
  }
}

class _Flags {
  bool mounted = true;
  bool disposed = false;
}
