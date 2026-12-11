import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dacx/l10n/app_localizations.dart';
import 'package:dacx/models/chapter_info.dart';
import 'package:dacx/models/playable_source.dart';
import 'package:dacx/playback/player_audio_session.dart';
import 'package:dacx/playback/player_controller.dart';
import 'package:dacx/playback/playback_controller.dart';
import 'package:dacx/screens/player/player_file_pickers.dart';
import 'package:dacx/screens/player/track_chapter_controller.dart';
import 'package:dacx/screens/player/widgets/player_bottom_dock.dart';
import 'package:dacx/services/debug_log_service.dart';
import 'package:dacx/services/headless_player_service.dart';
import 'package:dacx/services/playlist_service.dart';
import 'package:dacx/services/seek_preview_service.dart';
import 'package:dacx/services/settings_service.dart';
import 'package:dacx/theme/window_visuals.dart';
import 'package:dacx/widgets/queue_item_tile.dart';

import '../support/audit12_report.dart';
import '../support/player_screen_harness.dart';

final report = Audit12Report(
  'transport',
  expectedIds: [
    'M9.1',
    'M9.2',
    'M9.3',
    'M9.4',
    'M9.5',
    'M9.6',
    'M9.7',
    'M9.8',
    'M9.9',
  ],
);

const _playQueueTooltip = 'Play Queue';
const _muteKey = LogicalKeyboardKey.keyM;
const _subtitleKey = LogicalKeyboardKey.keyV;

PlayableSource _file(String name) => PlayableSource.file('/media/$name.mp3');

ChapterInfo _chapter(int index, String title, int seconds) => ChapterInfo(
  index: index,
  title: title,
  time: Duration(seconds: seconds),
);

final _chapters = [
  _chapter(0, 'Intro', 0),
  _chapter(1, 'Middle', 30),
  _chapter(2, 'End', 60),
];

PlaylistService _queue(WidgetTester tester) =>
    tester.widget<PlayerBottomDock>(find.byType(PlayerBottomDock)).playlist!;

Future<void> _pumpFor(WidgetTester tester, int ms) async {
  for (var elapsed = 0; elapsed < ms; elapsed += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _mount(WidgetTester tester, Widget app) async {
  PlayerScreenHarness.configureDesktopViewport(tester);
  await tester.pumpWidget(app);
  await _pumpFor(tester, 400);
}

Future<void> _press(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  bool ctrl = false,
}) async {
  if (ctrl) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(key);
  if (ctrl) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await _pumpFor(tester, 400);
}

Future<void> _settleMicrotasks() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Models a settings default other than 100 so a hardcoded 100 is visible.
class _MuteDefaultSettings extends SettingsService {
  _MuteDefaultSettings(super._prefs);

  @override
  double get volumeBeforeMute => 42;
}

/// Holds [setChapter] until the test completes [chapterGate].
class _GatedChapterService extends HeadlessPlayerService {
  Completer<void>? chapterGate;

  @override
  Future<bool> setChapter(int index) async {
    final gate = chapterGate;
    if (gate != null) await gate.future;
    return super.setChapter(index);
  }
}

ColorScheme get _scheme => ColorScheme.fromSeed(seedColor: Colors.teal);

Widget _app(Widget body) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: ThemeData(
    colorScheme: _scheme,
    useMaterial3: true,
    // Desktop themes shrink tap targets, which is the case under test.
    platform: TargetPlatform.macOS,
    extensions: [
      WindowVisuals.fromScheme(_scheme, blurEnabled: false, blurStrength: 0),
    ],
  ),
  home: Scaffold(body: body),
);

QueueItemTile _tile({required String name, String? reorderLabel}) {
  return QueueItemTile(
    name: name,
    isCurrent: false,
    isUrl: false,
    playLabel: 'Play',
    removeLabel: 'Remove',
    reorderLabel: reorderLabel,
    reorderIndex: reorderLabel == null ? null : 0,
    colorScheme: _scheme,
    onActivate: () {},
    onRemove: () {},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDownAll(report.write);

  setUp(PlayerScreenHarness.installChannelMocks);
  tearDown(PlayerScreenHarness.uninstallChannelMocks);

  group('Finding 25: mute memory', () {
    testWidgets('M9.1 unmute after a restart restores the volume before mute', (
      tester,
    ) async {
      final services = await PlayerScreenHarness.createServices(
        prefs: {'playback_volume': 20.0},
      );
      await _mount(
        tester,
        PlayerScreenHarness.wrap(
          settings: services.settings,
          debugLog: services.debugLog,
          updates: services.updates,
          playerService: HeadlessPlayerService(),
        ),
      );
      await _press(tester, _muteKey);
      expect(services.settings.volume, 0);

      // Restart: a new screen reads the same settings and no in-memory state.
      await tester.pumpWidget(const SizedBox());
      await _mount(
        tester,
        PlayerScreenHarness.wrap(
          settings: services.settings,
          debugLog: services.debugLog,
          updates: services.updates,
          playerService: HeadlessPlayerService(),
        ),
      );
      await _press(tester, _muteKey);
      expect(services.settings.volume, 20);
      await _pumpFor(tester, 1000);
      report.pass('M9.1');
    });

    testWidgets('M9.2 unmute with nothing stored does not give 100', (
      tester,
    ) async {
      final services = await PlayerScreenHarness.createServices(
        prefs: {'playback_volume': 0.0},
      );
      final prefs = await SharedPreferences.getInstance();
      final settings = _MuteDefaultSettings(prefs);
      expect(prefs.getDouble('volume_before_mute'), isNull);
      await _mount(
        tester,
        PlayerScreenHarness.wrap(
          settings: settings,
          debugLog: services.debugLog,
          updates: services.updates,
          playerService: HeadlessPlayerService(),
        ),
      );
      await _press(tester, _muteKey);
      expect(settings.volume, 42);
      await _pumpFor(tester, 1000);
      report.pass('M9.2');
    });
  });

  group('Finding 27: queue tap that fails', () {
    testWidgets('M9.3 a failed queue load leaves the index where it was', (
      tester,
    ) async {
      final sources = [_file('a'), _file('b'), _file('c')];
      final player = HeadlessPlayerService()..failOpenPaths([sources[1].value]);
      final services = await PlayerScreenHarness.createServices();
      await _mount(
        tester,
        PlayerScreenHarness.wrap(
          settings: services.settings,
          debugLog: services.debugLog,
          updates: services.updates,
          playerService: player,
          initialPlaylistSources: sources,
          initialPendingLoad: sources.first,
        ),
      );
      final queue = _queue(tester);
      expect(queue.index, 0);

      await tester.tap(find.byTooltip(_playQueueTooltip));
      await _pumpFor(tester, 400);
      await tester.tap(find.byKey(ValueKey('queue-1-${sources[1].value}')));
      await _pumpFor(tester, 800);
      expect(player.openAttemptPaths.last, sources[1].value);
      expect(queue.index, 0);
      report.pass('M9.3');
    });

    testWidgets('M9.3 a successful queue tap keeps the new index', (
      tester,
    ) async {
      final sources = [_file('a'), _file('b'), _file('c')];
      final player = HeadlessPlayerService();
      final services = await PlayerScreenHarness.createServices();
      await _mount(
        tester,
        PlayerScreenHarness.wrap(
          settings: services.settings,
          debugLog: services.debugLog,
          updates: services.updates,
          playerService: player,
          initialPlaylistSources: sources,
          initialPendingLoad: sources.first,
        ),
      );
      final queue = _queue(tester);

      await tester.tap(find.byTooltip(_playQueueTooltip));
      await _pumpFor(tester, 400);
      await tester.tap(find.byKey(ValueKey('queue-2-${sources[2].value}')));
      await _pumpFor(tester, 800);
      expect(player.openAttemptPaths.last, sources[2].value);
      expect(queue.index, 2);
      report.pass('M9.3');
    });
  });

  group('Finding 29: subtitle toggle memory', () {
    final subtitleTracks = [
      SubtitleTrack.no(),
      SubtitleTrack.auto(),
      const SubtitleTrack('1', 'One', null),
      const SubtitleTrack('2', 'Two', null),
      const SubtitleTrack('3', 'Three', null),
    ];

    testWidgets('M9.4 off then on returns to the remembered track 3', (
      tester,
    ) async {
      final player = HeadlessPlayerService();
      final services = await PlayerScreenHarness.createServices();
      await _mount(
        tester,
        PlayerScreenHarness.wrap(
          settings: services.settings,
          debugLog: services.debugLog,
          updates: services.updates,
          playerService: player,
          initialLoadedSource: _file('a'),
        ),
      );
      player.emitTracks(Tracks(subtitle: subtitleTracks));
      await _pumpFor(tester, 100);
      await player.setSubtitleTrack(subtitleTracks[4]);
      await _pumpFor(tester, 100);

      await _press(tester, _subtitleKey);
      expect(player.subtitleTrackCalls.last.id, 'no');
      await _press(tester, _subtitleKey);
      expect(player.subtitleTrackCalls.last.id, '3');
      report.pass('M9.4');
    });

    testWidgets(
      'M9.5 a remembered track that is gone falls back to the first',
      (tester) async {
        final player = HeadlessPlayerService();
        final services = await PlayerScreenHarness.createServices();
        await _mount(
          tester,
          PlayerScreenHarness.wrap(
            settings: services.settings,
            debugLog: services.debugLog,
            updates: services.updates,
            playerService: player,
            initialLoadedSource: _file('a'),
          ),
        );
        player.emitTracks(Tracks(subtitle: subtitleTracks));
        await _pumpFor(tester, 100);
        await player.setSubtitleTrack(subtitleTracks[4]);
        await _pumpFor(tester, 100);
        await _press(tester, _subtitleKey);

        player.emitTracks(Tracks(subtitle: subtitleTracks.sublist(0, 4)));
        await _pumpFor(tester, 100);
        await _press(tester, _subtitleKey);
        expect(player.subtitleTrackCalls.last.id, '1');
        report.pass('M9.5');
      },
    );
  });

  group('Finding 30: chapter edges', () {
    testWidgets('M9.6 next chapter on the last chapter does nothing', (
      tester,
    ) async {
      final player = HeadlessPlayerService();
      final osd = ValueNotifier<String?>(null);
      final services = await PlayerScreenHarness.createServices();
      await _mount(
        tester,
        PlayerScreenHarness.wrap(
          settings: services.settings,
          debugLog: services.debugLog,
          updates: services.updates,
          playerService: player,
          initialLoadedSource: _file('a'),
          initialChapters: _chapters,
          osdMessageProbe: osd,
        ),
      );
      await player.setProperty('chapter', '2');
      final callsBefore = player.propertyCalls.length;

      await _press(tester, LogicalKeyboardKey.arrowRight, ctrl: true);
      final chapterWrites = player.propertyCalls
          .skip(callsBefore)
          .where((call) => call.name == 'chapter');
      expect(chapterWrites, isEmpty);
      expect(osd.value, isNull);
      report.pass('M9.6');
    });

    testWidgets('M9.6 previous chapter still steps back from the last', (
      tester,
    ) async {
      final player = HeadlessPlayerService();
      final osd = ValueNotifier<String?>(null);
      final services = await PlayerScreenHarness.createServices();
      await _mount(
        tester,
        PlayerScreenHarness.wrap(
          settings: services.settings,
          debugLog: services.debugLog,
          updates: services.updates,
          playerService: player,
          initialLoadedSource: _file('a'),
          initialChapters: _chapters,
          osdMessageProbe: osd,
        ),
      );
      await player.setProperty('chapter', '2');

      await _press(tester, LogicalKeyboardKey.arrowLeft, ctrl: true);
      expect(player.properties['chapter'], '1');
      expect(osd.value, 'Chapter: Middle');
      report.pass('M9.6');
    });

    test(
      'M9.7 stepChapter does not throw when chapters shrink mid-step',
      () async {
        final services = await PlayerScreenHarness.createServices();
        final service = _GatedChapterService();
        await service.setProperty('chapter', '0');
        final player = PlayerController()..chapters = _chapters;
        final controller = TrackChapterController(
          settings: services.settings,
          playerService: service,
          audioSession: PlayerAudioSession(
            playerService: service,
            settings: services.settings,
            player: player,
          ),
          player: player,
          playback: PlaybackController(),
          pickers: PlayerFilePickers(
            settings: services.settings,
            restoreFocus: () {},
          ),
          log: (_, {message, detailsBuilder, severity = DebugSeverity.info}) {},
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

        final gate = Completer<void>();
        service.chapterGate = gate;
        final pending = controller.stepChapter(1);
        await _settleMicrotasks();
        player.chapters = [_chapters.first];
        gate.complete();
        await expectLater(pending, completes);
        report.pass('M9.7');
      },
    );
  });

  group('Finding 36: queue row controls', () {
    testWidgets('M9.8 remove button is at least 24x24', (tester) async {
      await tester.pumpWidget(_app(_tile(name: 'Track 1')));
      final size = tester.getSize(find.byType(IconButton));
      expect(size.width, greaterThanOrEqualTo(24));
      expect(size.height, greaterThanOrEqualTo(24));
      report.pass('M9.8');
    });

    testWidgets('M9.8 drag handle is at least 24x24', (tester) async {
      await tester.pumpWidget(
        _app(_tile(name: 'Track 1', reorderLabel: 'Reorder')),
      );
      final size = tester.getSize(find.byType(ReorderableDragStartListener));
      expect(size.width, greaterThanOrEqualTo(24));
      expect(size.height, greaterThanOrEqualTo(24));
      report.pass('M9.8');
    });
  });

  group('Finding 31: seek preview source', () {
    test('M9.9 loadedPath is cleared while the next source opens', () async {
      final gate = Completer<void>();
      final svc = SeekPreviewService(
        ensureForTesting: () async {},
        openForTesting: (path) async {
          if (path == '/b.mp4') await gate.future;
        },
      );
      addTearDown(svc.dispose);
      await svc.setEnabled(true);
      await svc.setSource('/a.mp4');
      expect(svc.loadedPath, '/a.mp4');

      final pending = svc.setSource('/b.mp4');
      await _settleMicrotasks();
      expect(svc.loadedPath, isNull);

      gate.complete();
      await pending;
      expect(svc.loadedPath, '/b.mp4');
      report.pass('M9.9');
    });

    test(
      'M9.9 a superseded source does not open after the newer one',
      () async {
        final ensureGate = Completer<void>();
        var ensures = 0;
        final opened = <String>[];
        final svc = SeekPreviewService(
          ensureForTesting: () async {
            ensures++;
            if (ensures == 1) await ensureGate.future;
          },
          openForTesting: (path) async => opened.add(path),
        );
        addTearDown(svc.dispose);
        await svc.setEnabled(true);

        final stale = svc.setSource('/b.mp4');
        await _settleMicrotasks();
        await svc.setSource('/c.mp4');
        expect(svc.loadedPath, '/c.mp4');

        ensureGate.complete();
        await stale;
        expect(opened, ['/c.mp4']);
        expect(svc.loadedPath, '/c.mp4');
        report.pass('M9.9');
      },
    );
  });
}
